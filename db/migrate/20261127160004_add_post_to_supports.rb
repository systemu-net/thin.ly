# "Support this post": which post a supporter paid from (CREATOR_PAGES.md §8).
class AddPostToSupports < ActiveRecord::Migration[7.2]
  def change
    add_reference :supports, :post, foreign_key: { on_delete: :nullify }
  end
end
