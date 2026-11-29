# What each post has gathered, kept as counters (re-counted nightly by
# SocialCountsJob), and who may comment on it: everyone, supporters and
# members, or nobody.
class AddEngagementToPosts < ActiveRecord::Migration[7.2]
  def change
    add_column :posts, :likes_count, :integer, null: false, default: 0
    add_column :posts, :comments_count, :integer, null: false, default: 0
    add_column :posts, :saves_count, :integer, null: false, default: 0
    add_column :posts, :comments_mode, :string, null: false, default: "everyone"
  end
end
