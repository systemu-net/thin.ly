require "rails_helper"

# The shop cover upload (onetime src/apis/uploads.js): presign, then
# PUT the file to the address it gives. Outside production that address is a
# stand-in on this app, and the image stays on this machine.
RSpec.describe "Shop cover uploads", type: :request do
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

  it "keeps the image on this machine: presign and upload" do
    upload = presign

    expect(response).to have_http_status(:ok)
    expect(upload["key"]).to match(%r{\Auploads/ai_images/#{user.id}/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\.jpg\z})
    expect(upload["upload_url"]).to start_with("/api/v1/uploads/local/")
    expect(upload["public_url"]).to eq("/#{upload['key']}")

    put_image(upload["upload_url"])

    expect(response).to have_http_status(:ok)
    expect(UploadStorage.root.join(upload["key"]).binread).to eq(image)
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
end
