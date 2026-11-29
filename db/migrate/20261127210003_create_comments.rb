# Comments on posts, with one level of replies (CREATOR_PAGES.md §8, phase 4).
# A creator or an admin removes a comment (`status` "removed", kept for the
# reports queue); its writer deletes it outright, replies and all.
class CreateComments < ActiveRecord::Migration[7.2]
  def change
    create_table :comments do |t|
      t.references :post, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :parent, index: false, foreign_key: { to_table: :comments, on_delete: :cascade }
      t.text :body, null: false
      t.string :status, null: false, default: "visible"
      t.integer :replies_count, null: false, default: 0
      t.datetime :removed_at
      t.references :removed_by, index: false, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end
    # A post's top-level comments newest first (parent_id IS NULL is an index
    # condition), and every comment of a post when it's deleted.
    add_index :comments, %i[post_id parent_id created_at id], name: "index_comments_on_post_thread"
    # A comment's replies, oldest first.
    add_index :comments, %i[parent_id created_at id], name: "index_comments_on_parent_thread"
  end
end
