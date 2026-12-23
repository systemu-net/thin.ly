require "rails_helper"

RSpec.describe "Profile photos", type: :request do
  let(:owner) { create(:user) }
  let(:other) { create(:user) }
  let(:profile) { owner.profile }
  let(:path) { "/api/v1/profiles/#{profile.handle}/photos" }

  def upload(name = "test_avatar.jpg")
    patch "/api/v1/user/avatar", params: { avatar: fixture_file_upload(name, "image/jpeg") }, headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    owner.reload
  end

  def photos(headers = {}, preview: false)
    get path, headers: headers, params: { preview: preview ? "1" : "0" }
    expect(response).to have_http_status(:ok)
    response.parsed_body.fetch("photos")
  end

  it "opens the current photo first, then private copies in reverse order, with the original timestamps" do
    profile.update!(handle: "alex.rivera", privacy: { "is_public" => true })
    expect(photos).to eq([])
    upload
    first = owner.avatar.file.read
    original_url = owner.avatar.url
    owner.update_column(:avatar_uploaded_at, 1.year.ago)
    uploaded = owner.avatar_uploaded_at.iso8601
    upload("test_avatar2.jpg")
    patch "/api/v1/user", params: { user: { avatar: fixture_file_upload("test_avatar.jpg", "image/jpeg") } },
          headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    gallery = photos
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(gallery.map { |photo| photo["id"] }).to eq([ nil, *owner.profile_photos.order(id: :desc).ids ])
    expect(gallery.size).to eq(3)
    expect(gallery.first["url"]).to eq(owner.reload.avatar.url)
    expect(gallery.first["url"]).not_to eq(original_url)
    expect(gallery.first["uploaded_at"]).to eq(owner.avatar_uploaded_at.iso8601)
    expect(gallery.last["uploaded_at"]).to eq(uploaded)
    get gallery.last["url"]
    expect(response).to have_http_status(:ok)
    expect(response.body.b).to eq(first.b)
    get gallery.last["url"].split("?").first
    expect(response).to have_http_status(:forbidden)
    travel 16.minutes do
      get gallery.last["url"]
      expect(response).to have_http_status(:forbidden)
      get photos.last["url"]
      expect(response).to have_http_status(:ok)
    end
  end

  it "does not timestamp or archive the generated pattern, or repeat photos on unrelated saves" do
    owner = create(:user, :with_generated_avatar)
    expect(owner.avatar_uploaded_at).to be_nil
    owner.update!(avatar: fixture_file_upload("test_avatar.jpg", "image/jpeg"))
    expect(owner.avatar_uploaded_at).to be_present
    owner.touch
    owner.save!
    expect(owner.profile_photos).to be_empty
  end

  it "archives the processed WebP, not the raw upload" do
    processing = AvatarUploader.enable_processing
    AvatarUploader.enable_processing = true
    upload
    original = owner.avatar.file.read
    expect(original.byteslice(8, 4)).to eq("WEBP")
    expect(MiniMagick::Image.open(owner.avatar.path).dimensions).to eq([ 960, 960 ])
    expect(MiniMagick::Image.open(owner.avatar.thumb.path).dimensions).to eq([ 100, 100 ])
    upload("test_avatar2.jpg")
    get photos.last["url"]
    expect(response.body.b).to eq(original.b)
  ensure
    AvatarUploader.enable_processing = processing
  end

  it "does not archive an avatar or change it when the hourly limit is reached" do
    upload
    url = owner.avatar.url
    allow(RequestThrottle).to receive(:allow?).and_call_original
    allow(RequestThrottle).to receive(:allow?).with("avatar:replace:#{owner.id}", anything).and_return(false)
    patch "/api/v1/user/avatar", params: { avatar: fixture_file_upload("test_avatar.jpg", "image/jpeg") },
          headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    expect(owner.reload.avatar.url).to eq(url)
    expect(owner.profile_photos).to be_empty
  end

  it "shows history by default but respects the photo toggle, private profiles, blocks and visitor preview" do
    upload
    upload
    expect(photos(auth_headers(other)).size).to eq(2)
    patch "/api/v1/profile", params: { profile: { privacy: { show_photo_history: false } } },
          headers: auth_headers(owner), as: :json
    expect(response).to have_http_status(:ok)
    expect(photos.size).to eq(1)
    expect(photos(auth_headers(owner), preview: true).size).to eq(1)
    expect(photos(auth_headers(owner)).size).to eq(2)
    Block.create!(blocker: owner, blocked: other)
    get path, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
    profile.update!(privacy: { "is_public" => false })
    get path
    expect(response).to have_http_status(:not_found)
    expect(photos(auth_headers(owner)).size).to eq(2)
  end

  it "does not archive an explicit removal and only lets the owner remove earlier photos" do
    upload
    upload
    photo = owner.profile_photos.sole
    deletion = "/api/v1/profile/photos/#{photo.id}"
    delete deletion, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
    delete "/api/v1/user/avatar", headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    expect(photos).to be_empty
    expect(photos(auth_headers(owner)).pluck("id")).to eq([ photo.id ])
    delete deletion, headers: auth_headers(owner)
    expect(response).to have_http_status(:no_content)
    expect(photos(auth_headers(owner))).to be_empty
    expect(MediaStorage.backend.head(photo.storage_key)).to be_nil
  end

  it "keeps the old photo if a replacement cannot be archived" do
    upload
    url = owner.avatar.url
    allow(MediaStorage.backend).to receive(:upload).and_raise(IOError)
    patch "/api/v1/user/avatar", params: { avatar: fixture_file_upload("test_avatar2.jpg", "image/jpeg") },
          headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    expect(owner.reload.avatar.url).to eq(url)
    expect(owner.avatar.file).to be_exists
    expect(owner.profile_photos).to be_empty
  end

  it "cleans up a staged private copy if the replacement rolls back" do
    upload
    original_url = owner.avatar.url
    key = nil
    User.transaction(requires_new: true) do
      owner.update!(avatar: fixture_file_upload("test_avatar2.jpg", "image/jpeg"))
      key = owner.profile_photos.sole.storage_key
      expect(MediaStorage.backend.head(key)).to be_present
      raise ActiveRecord::Rollback
    end
    expect(owner.reload.avatar.url).to eq(original_url)
    expect(owner.profile_photos).to be_empty
    expect(MediaStorage.backend.head(key)).to be_nil
  end

  it "rejects a stale replacement and deletes history with the account" do
    upload
    stale = User.find(owner.id)
    upload
    expect(stale.update(avatar: fixture_file_upload("test_avatar.jpg", "image/jpeg"))).to be(false)
    photo = owner.profile_photos.sole
    owner.destroy!
    expect(ProfilePhoto.exists?(photo.id)).to be(false)
    expect(MediaStorage.backend.head(photo.storage_key)).to be_nil
  end
end
