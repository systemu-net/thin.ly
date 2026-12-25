require "rails_helper"

RSpec.describe "Native videos", type: :request do
  include AuthHelpers

  let(:profile) { make_poster }
  let(:creator) { profile.user }
  let(:headers) { { "Authorization" => "Bearer #{ApiKey.generate!(user: creator, name: 'clips').plaintext}" } }
  let(:dir) { Pathname(Dir.mktmpdir("videos")) }

  before do
    stub_link_jobs
    MediaStorage.backend = MediaStorage::Local.new(dir)
    allow(MediaProcessJob).to receive(:perform_later)
  end

  after do
    MediaStorage.backend = nil
    FileUtils.rm_rf(dir)
  end

  def upload(bytes)
    post "/api/v1/media", params: { content_type: "video/mp4", byte_size: bytes.bytesize }, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(json["media"]).to include("kind" => "video", "visibility" => "private", "urls" => {})
    id = json.dig("media", "id")
    put json.dig("upload", "url"), params: bytes, headers: { "CONTENT_TYPE" => "video/mp4" }
    expect(response).to have_http_status(:ok)
    post "/api/v1/media/#{id}/complete", headers: headers
    expect(response).to have_http_status(:accepted)
    MediaAsset.find(id)
  end

  it "personalizes Studio only for the authenticated creator, even in download-only mode" do
    get "/api/v1/posts/studio", as: :json
    expect(response).to have_http_status(:unauthorized)
    allow(MediaStorage).to receive(:video_uploads_enabled?).with(creator).and_return(false)
    get "/api/v1/posts/studio?handle=other", headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(json).to include("can_post" => false, "max_seconds" => 90)
    build, promo = json["templates"]
    expect(build).to include("id" => "build", "destination" => "thin.ly/@maria")
    expect(build).not_to have_key("tagline")
    expect(promo).to include("id" => "promo", "destination" => "thin.ly", "example" => "thin.ly/@maria")
    expect(promo).to include("tagline" => "You create. thin.ly takes care of the rest.", "closing" => "Create your page")
    [ build, promo ].each do |template|
      expect(template["qr"].size).to be >= 21
      expect(template["qr"]).to all(match(/\A[01]{#{template["qr"].size}}\z/))
    end
    expect(creator.media_assets).to be_empty
  end

  it "personalizes automatic video drafts without promoting unpublished or private pages" do
    profile.update!(display_name: "IronVane", published_at: nil)
    get "/api/v1/posts/studio", headers: headers, as: :json
    expect(json["automatic"]).to include("title" => "IronVane", "outro" => false)
    profile.update!(published_at: Time.current, privacy: profile.privacy.merge("is_public" => false))
    expect(VideoStudio.for(profile)[:automatic][:outro]).to be(false)
    profile.update!(privacy: profile.privacy.merge("is_public" => true, "allow_follow" => false))
    expect(VideoStudio.for(profile)[:automatic]).to include(outro: true, closing: "Visit my page")
  end

  it "keeps the vertical aspect on Studio posts without allowing held videos to publish" do
    clip = ready_photo(creator, kind: "video", content_type: "video/mp4", status: "held", width: 720, height: 1280)
    body = { aspect: "9:16", photo_ids: [ clip.id ], status: "published" }
    post "/api/v1/posts", params: body, headers: headers, as: :json
    expect(response.status).to eq(422)
    expect(clip.reload.post_id).to be_nil
    clip.update!(status: "ready")
    post "/api/v1/posts", params: body, headers: headers, as: :json
    expect(response.status).to eq(201)
    expect(json.dig("post", "aspect")).to eq("9:16")
  end

  it "streams private local playback only with a valid signature and handles seeking" do
    key = "media/private/abc123/playback.mp4"
    store = MediaStorage.backend
    store.write(key, "0123456789")
    url = store.private_url(key, expires_in: 5.minutes)
    get url.split("?").first, headers: { "Range" => "bytes=0-1" }
    expect(response.status).to eq(403)
    get url
    expect(response.status).to eq(200)
    expect(response.body).to eq("0123456789")
    expect(response.media_type).to eq("video/mp4")
    get url, headers: { "Range" => "bytes=2-5" }
    expect(response.status).to eq(206)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["Content-Range"]).to eq("bytes 2-5/10")
    expect(response.body).to eq("2345")
    get url, headers: { "Range" => "bytes=99-100" }
    expect(response.status).to eq(416)
    expect(response.headers["Content-Range"]).to eq("bytes */10")
  end

  it "rejects oversized or disabled uploads before signing a PUT" do
    post "/api/v1/media", params: { content_type: "video/mp4", byte_size: 101.megabytes }, headers: headers, as: :json
    expect(response.status).to eq(413)
    allow(MediaStorage).to receive(:video_uploads_enabled?).and_return(false)
    post "/api/v1/media", params: { content_type: "video/mp4", byte_size: 100 }, headers: headers, as: :json
    expect(response.status).to eq(503)
    expect(creator.media_assets).to be_empty
  end

  it "rejects a disguised file and does not publish broken media" do
    clip = MediaPipeline.new(upload("not mp4")).call
    expect(clip.status).to eq("failed")
    expect(clip.api_json[:urls]).to eq({})
  end

  it "does not start scanning a video when the remaining budget cannot cover every sample" do
    clip = upload("video")
    allow(RekognitionUsage).to receive(:attempt_limit).and_return(1)
    allow(VideoTranscoder).to receive(:new).and_return(instance_double(VideoTranscoder, call: [ {}, %w[first last] ]))
    checker = MediaModeration::Rekognition.new
    expect(checker).not_to receive(:check)
    MediaPipeline.new(clip, moderation: checker).call
    expect(clip.reload.status).to eq("failed")
    expect(clip.error).to include("paused")
    expect(clip.variants).to be_empty
  end

  it "rejects overlong videos before encoding" do
    service = VideoTranscoder.new(dir.join("source"), dir)
    File.binwrite(dir.join("source"), "x" * 32)
    metadata = { streams: [ { codec_type: "video", codec_name: "h264", width: 320, height: 200 } ],
                 format: { duration: "90.1", tags: { major_brand: "isom" } } }
    expect(service).to receive(:run).once.with("ffprobe", any_args).and_return(metadata.to_json)
    expect { service.call }.to raise_error(MediaPipeline::Unreadable)
  end

  it "normalizes anamorphic pixels without stretching playback or poster frames" do
    skip "FFmpeg unavailable" unless system("ffmpeg", "-version", out: File::NULL, err: File::NULL)

    source = dir.join("anamorphic.mp4").to_s
    system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=size=720x576:duration=1",
      "-vf", "setsar=16/15", "-c:v", "libx264", source, exception: true)
    playback, frames = VideoTranscoder.new(source, dir).call
    [ playback.fetch("path"), frames.first ].each do |file|
      fields = "stream=width,height,sample_aspect_ratio,display_aspect_ratio"
      stream = JSON.parse(IO.popen([ "ffprobe", "-v", "error", "-show_entries", fields, "-of", "json", file ], &:read)).fetch("streams").sole
      expect(stream).to include("sample_aspect_ratio" => "1:1", "display_aspect_ratio" => "4:3")
      expect(stream.values_at("width", "height").max).to be <= 1280
    end
  end

  it "withdraws public playback and posters after a moderator takes a reported video down" do
    item = publish_post(profile, photos: 0)
    clip = ready_photo(creator, post: item, kind: "video", content_type: "video/mp4")
    clip.update!(variants: clip.variants.merge("playback" => { "key" => clip.variant_key("playback") }))
    keys = clip.variants.values.pluck("key")
    store = MediaStorage.backend
    keys.each { |key| store.write(key, "test content") }
    public_url = clip.url("playback")
    report = Report.create!(subject: item, reason: "spam")
    admin = create(:user, role: "admin")
    path = "/api/v1/admin/reports/#{report.id}"
    Report.transaction(requires_new: true) do
      patch path, params: { status: "actioned" }, headers: auth_headers(admin), as: :json
      expect(response).to have_http_status(:ok)
      expect(item.reload).to be_archived
      raise ActiveRecord::Rollback
    end
    expect(item.reload).to be_published
    expect(clip.reload).not_to be_private
    expect(keys.map { |key| store.head(key) }).to all(be_present)
    expect(store).to receive(:invalidate).with(match_array(keys)).once

    patch path, params: { status: "actioned" }, headers: auth_headers(admin), as: :json
    expect(response).to have_http_status(:ok)
    expect(item.reload).to be_archived
    expect(clip.reload).to be_private
    expect(clip.variants.values.pluck("key")).to all(start_with("media/private/"))
    expect(keys.map { |key| store.head(key) }).to all(be_nil)
    get public_url
    expect(response).to have_http_status(:not_found)
    get clip.url("playback")
    expect(response.body).to eq("test content")
  end

  it "disallows mixed carousels and videos as covers" do
    clip = ready_photo(creator, kind: "video", content_type: "video/mp4")
    photo = ready_photo(creator)
    post "/api/v1/posts", params: { photo_ids: [ clip.id, photo.id ], status: "draft" }, headers: headers, as: :json
    expect(response.status).to eq(422)
    expect(profile.update(cover_media_asset_id: clip.id)).to be(false)
  end

  it "counts playback separately from views without exposing a locked URL" do
    item = publish_post(profile, photos: 0)
    clip = ready_photo(creator, kind: "video", content_type: "video/mp4", post: item)
    clip.update!(variants: clip.variants.merge("playback" => { "key" => clip.variant_key("playback"), "duration_ms" => 1234 }))
    item.reload
    path = "/api/v1/profiles/#{profile.handle}/posts/#{item.code}"
    get path
    expect(json.dig("post", "photos", 0, "video_url")).to end_with("playback.mp4")
    with_fake_redis do
      %w[complete play play complete complete play].each do |event|
        post "#{path}/playback", params: { event: event, media_id: clip.id, playback_id: "a" * 32 },
          headers: { "User-Agent" => "Mozilla/5.0" }, as: :json
        expect(response.status).to eq(204)
      end
    end
    expect(PostPresenter.stats_for([ item ])[item.id]).to include(views: 0, video_plays: 1, video_completions: 1)
    allow(item).to receive(:members_only?).and_return(true)
    locked = PostPresenter.full(item, profile: profile)
    expect(locked[:photos].first[:src]).to be_nil
    expect(locked.to_json).not_to include("playback.mp4")
  end

  if ENV["IRONVANE_VIDEO_DIR"]
    clips = Dir.glob(File.join(ENV.fetch("IRONVANE_VIDEO_DIR"), "*.mp4")).sort
    raise "No IronVane clips" if clips.empty?

    clips.each do |path|
      it "uploads, normalizes and streams #{File.basename(path)}" do
        clip = upload(File.binread(path))
        MediaProcessJob.perform_now(clip.id)
        expect(clip.reload.status).to eq("ready"), clip.error
        expect(clip.duration_ms).to be_between(1, 90_000)
        expect(clip.moderation["sampled_frames"]).to be_positive
        expect(clip.api_json[:urls].keys).to include("grid", "master", "playback")
        playback = MediaStorage.backend.path_for(clip.variants.dig("playback", "key"))
        streams = lambda do |file|
          JSON.parse(IO.popen([ "ffprobe", "-v", "error", "-show_entries", "stream=codec_type,codec_name", "-of", "json", file.to_s ], &:read)).fetch("streams")
        end
        output = streams.call(playback)
        expect(output.find { |s| s["codec_type"] == "video" }["codec_name"]).to eq("h264")
        audio = streams.call(path).any? { |s| s["codec_type"] == "audio" }
        expect(output.find { |s| s["codec_type"] == "audio" }&.fetch("codec_name")).to eq(audio ? "aac" : nil)
        expect([ clip.width, clip.height ].max).to be <= 1280
        get clip.url("playback"), headers: { "Range" => "bytes=0-15" }
        expect(response.status).to eq(206)
        expect(response.media_type).to eq("video/mp4")
        expect(response.body.bytesize).to eq(16)
        expect(response.body[4, 4]).to eq("ftyp")
        get clip.url("playback").split("?").first
        expect(response.status).to eq(403)
        post "/api/v1/posts", params: { photo_ids: [ clip.id ], status: "published" }, headers: headers, as: :json
        expect(response.status).to eq(201)
        expect(clip.reload.url("playback")).to include("/public/")
        profile.enable_feature!(:members)
        patch "/api/v1/posts/#{clip.post_id}", params: { audience: "members" }, headers: headers, as: :json
        expect(response.status).to eq(200)
        expect(clip.reload.url("playback")).to include("/private/", "?sig=")
        get "/api/v1/profiles/#{profile.handle}/posts/#{clip.post.code}"
        expect(json.dig("post", "locked")).to be(true)
        expect(response.body).not_to include("playback.mp4")
      end
    end
  end
end
