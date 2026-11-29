# Posts and the grid (CREATOR_PAGES.md §8, phase 2).
#
# A post's photos are the media_assets phase 1 made (upright, sized, no
# location data), now attached to it in order with their alt text. A post gets
# its own short link when it first leaves draft; the link's code is the post's
# address: thin.ly/@handle/p/<code>.
class CreatePosts < ActiveRecord::Migration[7.2]
  def change
    create_table :posts do |t|
      t.references :profile, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :link, foreign_key: { on_delete: :nullify }, index: { unique: true }
      t.string :code
      t.text :caption
      t.string :status, null: false, default: "draft"
      t.string :audience, null: false, default: "public"
      t.string :aspect, null: false, default: "4:5"
      t.datetime :published_at
      t.datetime :scheduled_at
      t.datetime :pinned_at
      t.boolean :ask_for_support, null: false, default: false
      t.boolean :show_support_count, null: false, default: false
      t.integer :photos_count, null: false, default: 0
      t.timestamps
    end
    add_index :posts, :code, unique: true, where: "code IS NOT NULL"
    # The grid and the viewer's next/previous: newest first, published only.
    add_index :posts, %i[profile_id published_at id], order: { published_at: :desc, id: :desc },
                                                      where: "status = 'published'", name: "index_posts_published_grid"
    add_index :posts, %i[profile_id status updated_at], name: "index_posts_on_profile_status_updated"
    add_index :posts, :scheduled_at, where: "status = 'scheduled'", name: "index_posts_due"

    change_table :media_assets, bulk: true do |t|
      t.references :post, foreign_key: { on_delete: :nullify }, index: false
      t.integer :position, null: false, default: 0
      t.text :alt_text
      t.jsonb :moderation, null: false, default: {}
    end
    add_index :media_assets, %i[post_id position]

    create_table :tags do |t|
      t.string :name, null: false
      t.timestamps
    end
    add_index :tags, :name, unique: true

    create_table :post_tags do |t|
      t.references :post, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :tag, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
    end
    add_index :post_tags, %i[post_id tag_id], unique: true
  end
end
