# Liking and saving posts (CREATOR_PAGES.md §8, phase 4). One row per person
# and post, inserted with ON CONFLICT DO NOTHING, so a double tap counts once.
class CreatePostLikesAndSaves < ActiveRecord::Migration[7.2]
  def change
    create_table :post_likes do |t|
      t.references :post, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
    end
    add_index :post_likes, %i[post_id user_id], unique: true

    create_table :post_saves do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :post, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
    end
    add_index :post_saves, %i[user_id post_id], unique: true
    # Someone's Saved tab, newest save first.
    add_index :post_saves, %i[user_id created_at id], order: { created_at: :desc, id: :desc }, name: "index_post_saves_newest_per_user"
  end
end
