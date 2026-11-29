# Hidden words (CREATOR_PAGES.md §11, phase 4): the words and phrases a creator
# doesn't want under their posts. A comment containing one is held for them to
# review (`comments.status` "held"), with the words that held it.
class AddHiddenWords < ActiveRecord::Migration[7.2]
  def change
    add_column :profiles, :hidden_words, :jsonb, null: false, default: []
    add_column :comments, :held_for, :jsonb, null: false, default: []
    # The creator's review list: what's held, newest first, by post.
    add_index :comments, %i[post_id created_at], where: "status = 'held'", name: "index_comments_held"
  end
end
