require "rails_helper"

# The wide photo across the top of a creator's page, with their profile photo
# on it, LinkedIn-style (CREATOR_PAGES.md, "Cover photo"). The photo itself is
# uploaded like a post's (POST /api/v1/media); these are the steps after.
RSpec.describe "Cover photo", type: :request do
  include AuthHelpers

  let(:creator) { create(:user) }
  let!(:profile) { creator.profile.tap { |page| page.update!(handle: "maria") } }

  before { allow(MediaStorage.backend).to receive(:delete) }

  def set_cover(asset, as: creator)
    put "/api/v1/profile/cover", params: { media_id: asset.id }, headers: auth_headers(as), as: :json
  end

  it "puts an uploaded photo across the top of the page for everyone" do
    photo = ready_photo(creator, crop: { "focal_x" => 0.5, "focal_y" => 0.3 })

    set_cover(photo)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("cover_media_id" => photo.id, "cover_photo_status" => "ready")
    expect(response.parsed_body["cover_photo"]).to include("src" => a_string_including("/w1080.webp"), "focal_y" => 0.3)

    get "/api/v1/profiles/maria"
    cover = response.parsed_body["cover_photo"]
    expect(cover).to include("width" => 2000, "height" => 2500, "placeholder" => "data:image/webp;base64,AAAA",
                             "color" => "#a0b0c0", "focal_x" => 0.5, "focal_y" => 0.3)
    expect(cover["srcset"]).to include("320w", "1080w")
    # Which photo it is, and its state, are the owner's business.
    expect(response.parsed_body).not_to include("cover_media_id", "cover_photo_status")

    get "/api/v1/profiles/maria", headers: auth_headers(creator)
    expect(response.parsed_body).to include("cover_media_id" => photo.id, "cover_photo_status" => "ready")
    get "/api/v1/profile", headers: auth_headers(creator)
    expect(response.parsed_body).to include("cover_media_id" => photo.id, "cover_photo" => a_hash_including("focal_y" => 0.3))
  end

  it "deletes the photo it replaces, and goes back to the page's colour when removed" do
    first = ready_photo(creator)
    set_cover(first)
    second = ready_photo(creator)
    set_cover(second)

    expect(MediaAsset.exists?(first.id)).to be(false)
    expect(profile.reload.cover_media_asset_id).to eq(second.id)

    delete "/api/v1/profile/cover", headers: auth_headers(creator)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("cover_photo" => nil, "cover_media_id" => nil, "cover_photo_status" => nil)
    expect(MediaAsset.exists?(second.id)).to be(false)
    expect(profile.reload.cover_media_asset_id).to be_nil
    get "/api/v1/profiles/maria"
    expect(response.parsed_body["cover_photo"]).to be_nil
  end

  it "only takes the owner's own ready photo that isn't in a post" do
    set_cover(ready_photo(create(:user)))
    expect(response).to have_http_status(:not_found)

    set_cover(ready_photo(creator, status: "processing"))
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]).to eq("That photo isn't ready yet. Try again in a moment.")

    make_poster(creator)
    set_cover(publish_post(profile.reload).photos.first)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]).to eq("That photo is in a post. Upload it again for your cover.")

    set_cover(ready_photo(creator, visibility: "private"))
    expect(response).to have_http_status(:unprocessable_content)

    put "/api/v1/profile/cover", params: { media_id: ready_photo(creator).id }, as: :json
    expect(response).to have_http_status(:unauthorized)

    expect(profile.reload.cover_media_asset_id).to be_nil
  end

  it "keeps a held photo from visitors until it's cleared" do
    held = ready_photo(creator, status: "held")

    set_cover(held)

    expect(response.parsed_body).to include("cover_photo" => nil, "cover_photo_status" => "held")
    get "/api/v1/profiles/maria"
    expect(response.parsed_body["cover_photo"]).to be_nil

    held.update!(status: "ready")
    get "/api/v1/profiles/maria"
    expect(response.parsed_body["cover_photo"]).to be_present

    held.update!(status: "failed", variants: {})
    get "/api/v1/profiles/maria", headers: auth_headers(creator)
    expect(response.parsed_body).to include("cover_photo" => nil, "cover_photo_status" => "removed")
  end

  it "moves where the photo sits without cutting a grid tile for it" do
    photo = ready_photo(creator)
    set_cover(photo)
    expect(MediaPipeline).not_to receive(:new)

    patch "/api/v1/media/#{photo.id}", params: { focal_x: 0.5, focal_y: 0.2 }, headers: auth_headers(creator), as: :json

    expect(response).to have_http_status(:ok)
    get "/api/v1/profiles/maria"
    expect(response.parsed_body.dig("cover_photo", "focal_y")).to eq(0.2)
  end

  it "isn't on a private page's placeholder" do
    set_cover(ready_photo(creator))
    profile.update!(privacy: profile.privacy.merge("is_public" => false))

    get "/api/v1/profiles/maria"

    expect(response.parsed_body).to include("private" => true)
    expect(response.parsed_body).not_to have_key("cover_photo")
  end
end
