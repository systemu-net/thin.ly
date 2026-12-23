require "rails_helper"

# CREATOR_PAGES.md §9 and §11: a held photo waits for a person.
RSpec.describe "Held photos (admin)", type: :request do
  include AuthHelpers

  let(:profile) { make_poster }
  let(:admin) { create(:user, role: "admin") }
  let!(:held) do
    ready_photo(profile.user, status: "held", moderation: { "decision" => "hold", "labels" => [ { "name" => "Violence", "confidence" => 91.0 } ] })
  end

  it "is invisible to everyone but admins" do
    get "/api/v1/admin/held_photos", headers: auth_headers(profile.user)
    expect(response).to have_http_status(:not_found)

    get "/api/v1/admin/held_photos", headers: auth_headers(create(:user, role: "sales"))
    expect(response).to have_http_status(:not_found)
  end

  it "lists held photos with why they were held" do
    get "/api/v1/admin/held_photos", headers: auth_headers(admin)

    photo = response.parsed_body["photos"].first
    expect(photo).to include("id" => held.id, "creator" => { "handle" => "maria", "href" => "/@maria" })
    expect(photo["labels"]).to eq([ { "name" => "Violence", "confidence" => 91.0 } ])
    expect(photo["preview"]).to include("/w640.webp")
  end

  it "allows a photo, so its post can go out" do
    patch "/api/v1/admin/held_photos/#{held.id}", params: { decision: "allow" }, headers: auth_headers(admin), as: :json

    expect(held.reload).to be_ready
    expect(held.moderation).to include("decision" => "allowed", "reviewed_by" => admin.id)
  end

  it "moves every approved public copy even if the composer loaded a held photo" do
    Dir.mktmpdir do |dir|
      store = MediaStorage::Local.new(dir)
      allow(MediaStorage).to receive(:backend).and_return(store)
      post = profile.posts.create!(user: profile.user, audience: "members")
      public_keys = held.variants.values.pluck("key")
      private_variants = held.variants.transform_values { |v| v.merge("key" => v["key"].sub("/public/", "/private/")) }
      held.update!(post: post, variants: private_variants)
      with_media_files(held)
      post.photos.load

      patch "/api/v1/admin/held_photos/#{held.id}", params: { decision: "allow" }, headers: auth_headers(admin), as: :json
      expect(response).to have_http_status(:ok)
      expect(public_keys.map { |key| store.head(key) }).to all(be_present)
      expect(store).to receive(:invalidate).with(match_array(public_keys))
      post.place_photos!

      expect(held.reload).to have_attributes(status: "ready", visibility: "private", variants: private_variants)
      expect(public_keys.map { |key| store.head(key) }).to all(be_nil)
      expect(held.url).to include("/private/", "?sig=")
    end
  end

  it "keeps ordinary review files private until approval and honors a change of audience" do
    skip "ImageMagick is not installed" unless PhotoFixtures.imagemagick?
    Dir.mktmpdir do |dir|
      store = MediaStorage::Local.new(dir)
      allow(MediaStorage).to receive(:backend).and_return(store)
      path = PhotoFixtures.make(Pathname(dir).join("source.jpg"), "-size", "320x200", "xc:gray")
      asset = profile.user.media_assets.create!(status: "uploaded", content_type: "image/jpeg", byte_size: File.size(path))
      store.write(asset.upload_key, File.binread(path))
      MediaPipeline.new(asset, moderation: double(check: :hold)).call
      expect(asset.url("grid")).to be_nil
      expect(asset.api_json).to include(urls: {}, placeholder: nil)
      asset.move_to!("private")
      asset.move_to!("public")
      expect(asset.variants.values.pluck("key")).to all(start_with("media/private/"))
      get "/api/v1/admin/held_photos", headers: auth_headers(admin)
      row = response.parsed_body.fetch("photos").find { |photo| photo["id"] == asset.id }
      expect(row["preview"]).to include("/private/", "?sig=")
      patch "/api/v1/admin/held_photos/#{asset.id}", params: { decision: "allow" }, headers: auth_headers(admin), as: :json
      expect(asset.reload).to be_ready
      expect(asset.variants.values.pluck("key")).to all(start_with("media/public/"))
      expect(store.head(asset.variants.dig("grid", "key"))).to be_present
    end
  end

  it "removes a photo and its files" do
    allow(MediaStorage.backend).to receive(:delete)

    patch "/api/v1/admin/held_photos/#{held.id}", params: { decision: "remove" }, headers: auth_headers(admin), as: :json

    expect(held.reload).to have_attributes(status: "failed", variants: {}, error: "This photo can't be posted on thin.ly.")
    expect(MediaStorage.backend).to have_received(:delete).with(*Array.new(5) { a_string_starting_with("media/public/") }, held.upload_key)
  end
end
