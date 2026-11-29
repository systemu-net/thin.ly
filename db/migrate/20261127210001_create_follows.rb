# Following a creator's page (CREATOR_PAGES.md §8, phase 4). One row per
# follower and page; `profiles.followers_count` and the follower's own
# `following_count` (both already there) are kept in step with it.
class CreateFollows < ActiveRecord::Migration[7.2]
  def change
    create_table :follows do |t|
      t.references :follower, null: false, index: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :profile, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.timestamps
    end
    add_index :follows, %i[follower_id profile_id], unique: true
    # The owner's list of followers, newest first.
    add_index :follows, %i[profile_id created_at id], order: { created_at: :desc, id: :desc }, name: "index_follows_newest_per_profile"
  end
end
