# The wide photo across the top of a creator's page, with their profile photo
# on it, the way LinkedIn does it (CREATOR_PAGES.md, "Cover photo"). It's an
# ordinary creator-page photo (media_assets), so it gets the same sizes, blur
# while loading and safety check as a post's photos.
class AddCoverMediaAssetToProfiles < ActiveRecord::Migration[7.2]
  def change
    add_reference :profiles, :cover_media_asset, foreign_key: { to_table: :media_assets, on_delete: :nullify }
  end
end
