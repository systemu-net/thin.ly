require "rails_helper"

# The upload round trip a browser makes (CREATOR_PAGES.md §9), against the
# local stand-in for S3 that development and test use.
RSpec.describe "Photo uploads", type: :request do
  include AuthHelpers

  let(:user) { create(:user) }
  let(:dir) { Pathname(Dir.mktmpdir("media-request-spec")) }
  let(:photo) { PhotoFixtures.make(dir.join("photo.jpg"), "-size", "1600x1200", "plasma:fractal", "-seed", "5") }

  before do
    skip "ImageMagick is not installed" unless PhotoFixtures.imagemagick?
    MediaStorage.backend = MediaStorage::Local.new(dir.join("store"))
  end

  after do
    MediaStorage.backend = nil
    FileUtils.rm_rf(dir)
  end

  def start(content_type: "image/jpeg", byte_size: File.size(photo), as: user)
    post "/api/v1/media", params: { content_type: content_type, byte_size: byte_size }, headers: auth_headers(as), as: :json
    response.parsed_body
  end

  def put_file(upload, body = File.binread(photo), content_type: "image/jpeg")
    put upload["url"], params: body, headers: { "CONTENT_TYPE" => content_type }
  end

  it "stops new uploads, imports and completion when paused but allows reads and removal" do
    started = start(byte_size: 15)
    id = started.dig("media", "id")
    allow(MediaStorage).to receive(:photo_uploads_enabled?).and_return(false)
    expect(MediaImport).not_to receive(:addresses_for)
    expect { start(byte_size: 15) }.not_to change(MediaAsset, :count)
    expect(response).to have_http_status(:service_unavailable)
    post "/api/v1/media", params: { url: "https://example.org/test.jpg" }, headers: auth_headers(user), as: :json
    expect(response).to have_http_status(:service_unavailable)
    expect { MediaImport.call(user: user, url: "https://example.org/test.jpg") }.to raise_error(MediaImport::Error)
    post "/api/v1/media/#{id}/complete", headers: auth_headers(user)
    expect(response).to have_http_status(:service_unavailable)
    get "/api/v1/media/#{id}", headers: auth_headers(user)
    expect(response).to have_http_status(:ok)
    delete "/api/v1/media/#{id}", headers: auth_headers(user)
    expect(response).to have_http_status(:no_content)
  end

  it "goes from upload to ready sizes, served from the local folder" do
    started = start
    expect(response).to have_http_status(:created)
    expect(started.dig("media", "status")).to eq("uploading")

    put_file(started["upload"])
    expect(response).to have_http_status(:ok)

    post "/api/v1/media/#{started.dig('media', 'id')}/complete", headers: auth_headers(user)
    expect(response).to have_http_status(:accepted)

    get "/api/v1/media/#{started.dig('media', 'id')}", headers: auth_headers(user)
    media = response.parsed_body["media"]
    expect(media["status"]).to eq("ready")
    expect(media["urls"].keys).to include("w320", "w1080", "grid")
    expect(media["srcset"]).to include("320w")
    expect(media["placeholder"]).to start_with("data:image/webp;base64,")

    get media["urls"]["w640"]
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("image/webp")
  end

  it "processes a Studio enhancement as a new photo without inheriting approval" do
    path = ENV.fetch("STUDIO_PHOTO") { PhotoFixtures.make(dir.join("studio.webp"), "-size", "640x800", "gradient:blue-orange") }
    bytes = File.binread(path)
    source = ready_photo(user)
    started = start(content_type: "image/webp", byte_size: bytes.bytesize)
    id = started.dig("media", "id")
    expect(id).not_to eq(source.id)
    expect(started.dig("media", "status")).to eq("uploading")
    put_file(started.fetch("upload"), bytes, content_type: "image/webp")
    expect(MediaModeration.current).to receive(:check).and_call_original
    post "/api/v1/media/#{id}/complete", headers: auth_headers(user)
    expect(response).to have_http_status(:accepted)
    expect(MediaAsset.find(id)).to be_ready
    expect(source.reload).to be_ready
  end

  it "is safe to say 'done' twice" do
    started = start
    put_file(started["upload"])
    2.times { post "/api/v1/media/#{started.dig('media', 'id')}/complete", headers: auth_headers(user) }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("media", "status")).to eq("ready")
  end

  it "says when the photo never arrived" do
    started = start

    post "/api/v1/media/#{started.dig('media', 'id')}/complete", headers: auth_headers(user)

    expect(response).to have_http_status(:unprocessable_content)
  end

  it "takes only photo types, up to 25 MB" do
    start(content_type: "application/pdf")
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]).to include("JPEG, PNG, WebP, GIF or HEIC")

    start(byte_size: 26.megabytes)
    expect(response).to have_http_status(:content_too_large)
  end

  it "refuses an upload address that was tampered with, or the wrong type" do
    started = start

    put "#{started['upload']['url']}x", params: "data", headers: { "CONTENT_TYPE" => "image/jpeg" }
    expect(response).to have_http_status(:forbidden)

    put_file(started["upload"], content_type: "image/png")
    expect(response).to have_http_status(:unsupported_media_type)
  end

  it "keeps each person's photos to themselves" do
    started = start
    put_file(started["upload"])
    id = started.dig("media", "id")

    get "/api/v1/media/#{id}", headers: auth_headers(create(:user))
    expect(response).to have_http_status(:not_found)

    delete "/api/v1/media/#{id}", headers: auth_headers(create(:user))
    expect(response).to have_http_status(:not_found)

    post "/api/v1/media", params: { content_type: "image/jpeg", byte_size: 10 }, as: :json
    expect(response).to have_http_status(:unauthorized)
  end

  it "deletes the files with the photo" do
    started = start
    put_file(started["upload"])
    id = started.dig("media", "id")
    post "/api/v1/media/#{id}/complete", headers: auth_headers(user)
    keys = MediaAsset.find(id).variants.values.map { |variant| variant["key"] }

    delete "/api/v1/media/#{id}", headers: auth_headers(user)

    expect(response).to have_http_status(:no_content)
    keys.each { |key| expect(MediaStorage.backend.head(key)).to be_nil }
  end

  it "serves a private photo only with its signed address" do
    started = start
    put_file(started["upload"])
    asset = MediaAsset.find(started.dig("media", "id"))
    asset.update!(visibility: "private")
    post "/api/v1/media/#{asset.id}/complete", headers: auth_headers(user)

    signed = asset.reload.url("w320")
    get signed
    expect(response).to have_http_status(:ok)

    get signed.split("?").first
    expect(response).to have_http_status(:forbidden)
  end

  it "clears uploads that were started and never finished" do
    stale = user.media_assets.create!(content_type: "image/jpeg", byte_size: 10, created_at: 2.days.ago)
    fresh = user.media_assets.create!(content_type: "image/jpeg", byte_size: 10)

    MediaCleanupJob.new.perform

    expect(MediaAsset.exists?(stale.id)).to be(false)
    expect(MediaAsset.exists?(fresh.id)).to be(true)
  end
end
