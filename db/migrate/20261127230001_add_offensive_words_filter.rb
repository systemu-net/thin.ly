# Common offensive words (CREATOR_PAGES.md §11, phase 4): thin.ly's ready-made
# hidden words (config/offensive_words.txt). On for every page unless its
# owner switches it off; a comment it holds says so, rather than quoting.
class AddOffensiveWordsFilter < ActiveRecord::Migration[7.2]
  def change
    add_column :profiles, :hide_offensive_comments, :boolean, null: false, default: true
    add_column :comments, :held_offensive, :boolean, null: false, default: false
  end
end
