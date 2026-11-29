# Highlights: round covers above the grid that open a curated set of posts
# (CREATOR_PAGES.md §1).
class CreateCollections < ActiveRecord::Migration[7.2]
  def change
    create_table :collections do |t|
      t.references :profile, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :title, null: false
      t.references :cover_media_asset, foreign_key: { to_table: :media_assets, on_delete: :nullify }
      t.integer :position, null: false, default: 0
      t.timestamps
    end
    add_index :collections, %i[profile_id position]

    create_table :collection_posts do |t|
      t.references :collection, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :post, null: false, foreign_key: { on_delete: :cascade }
      t.integer :position, null: false, default: 0
      t.timestamps
    end
    add_index :collection_posts, %i[collection_id post_id], unique: true
    add_index :collection_posts, %i[collection_id position]
  end
end
