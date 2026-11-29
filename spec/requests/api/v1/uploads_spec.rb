require "rails_helper"

# The page builder's image upload (onetime src/apis/uploads.js): presign, then
# PUT the file to the address it gives. Outside production that address is a
# stand-in on this app, and the image stays on this machine.
RSpec.describe "Page builder image uploads", type: :request do
  include AuthHelpers

  let(:user) { create(:user) }
  let(:image) { Rails.root.join("spec/fixtures/files/test_avatar.jpg").binread }

  after { FileUtils.rm_rf(UploadStorage.root.join("uploads/ai_images")) }

  def presign(content_type = "image/jpeg", as: user)
    post "/api/v1/uploads/presign", params: { content_type: content_type }, headers: auth_headers(as), as: :json
    response.parsed_body
  end

  def put_image(url, content_type: "image/jpeg")
    put url, params: image, headers: { "CONTENT_TYPE" => content_type }
  end

  it "keeps the image on this machine: presign, upload, read back" do
    upload = presign

    expect(response).to have_http_status(:ok)
    expect(upload["key"]).to match(%r{\Auploads/ai_images/#{user.id}/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\.jpg\z})
    expect(upload["upload_url"]).to start_with("/api/v1/uploads/local/")
    expect(upload["public_url"]).to eq("/#{upload['key']}")

    put_image(upload["upload_url"])

    expect(response).to have_http_status(:ok)
    expect(UploadStorage.root.join(upload["key"]).binread).to eq(image)
    expect(S3Uploads.read_base64(upload["key"])).to eq([ Base64.strict_encode64(image), "image/jpeg" ])
  end

  it "refuses a changed address, another kind of file and anything too big" do
    upload = presign

    put_image("#{upload['upload_url']}x")
    expect(response).to have_http_status(:forbidden)

    put_image(upload["upload_url"], content_type: "image/png")
    expect(response).to have_http_status(:unsupported_media_type)

    stub_const("S3Uploads::MAX_BYTES", 10)
    put_image(upload["upload_url"])
    expect(response).to have_http_status(:content_too_large)

    expect(UploadStorage.root.join(upload["key"])).not_to exist
  end

  it "asks for a sign-in and a supported image type" do
    post "/api/v1/uploads/presign", params: { content_type: "image/jpeg" }, as: :json
    expect(response).to have_http_status(:unauthorized)

    presign("application/pdf")
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "has no local upload address where uploads go to S3" do
    upload = presign
    allow(S3Uploads).to receive(:local?).and_return(false)

    put_image(upload["upload_url"])

    expect(response).to have_http_status(:not_found)
  end

  it "presigns a real S3 address where uploads go to S3" do
    allow(S3Uploads).to receive_messages(
      local?: false,
      configured?: true,
      bucket: "thinly-test",
      client: Aws::S3::Client.new(stub_responses: true, region: "us-east-1", credentials: Aws::Credentials.new("test", "test"))
    )

    upload = presign

    s3_address = %r{\Ahttps://thinly-test\.s3[.a-z0-9-]*\.amazonaws\.com/uploads/ai_images/#{user.id}/}
    expect(upload["upload_url"]).to match(s3_address).and include("X-Amz-Signature")
    expect(upload["public_url"]).to match(s3_address)
  end

  describe "making a page from uploaded images" do
    it "only shows the model images this person uploaded" do
      own = "uploads/ai_images/#{user.id}/#{SecureRandom.uuid}.png"
      someone_elses = "uploads/ai_images/#{user.id + 1}/#{SecureRandom.uuid}.png"
      allow(PageGeneratorService).to receive(:new).and_return(instance_double(PageGeneratorService, call: { "title" => "Bakery" }))

      post "/api/v1/brand_pages/generate", params: {
        prompt: "A page for my bakery",
        images: [
          { key: own, url: "/#{own}" },
          { key: someone_elses, url: "/#{someone_elses}" },
          { key: "../../config/master.key", url: "/x" },
          { key: "uploads/user/avatar/1/avatar.webp", url: "/y" }
        ]
      }, headers: auth_headers(user), as: :json

      expect(response).to have_http_status(:ok)
      expect(PageGeneratorService).to have_received(:new).with(hash_including(images: [ { "key" => own, "url" => "/#{own}" } ]))
    end

    it "never reads back a file that is not an uploaded image" do
      expect { S3Uploads.read_base64("../../config/master.key") }.to raise_error(ArgumentError)
      expect { S3Uploads.read_base64("uploads/user/avatar/1/avatar.webp") }.to raise_error(ArgumentError)
    end
  end
end
