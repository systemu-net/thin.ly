class AddReactionToPostLikes < ActiveRecord::Migration[8.1]
  def change
    add_column :post_likes, :reaction, :string, default: "heart", null: false
    add_check_constraint :post_likes, "reaction IN ('heart', 'thumbs_up', 'smile', 'laugh', 'wow', 'fire')",
                         name: "post_likes_valid_reaction"
  end
end
