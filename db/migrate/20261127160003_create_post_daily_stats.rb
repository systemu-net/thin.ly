# Post insights without a row per view: one row per post per day
# (CREATOR_PAGES.md §8). Link clicks and supports already have their own rows.
class CreatePostDailyStats < ActiveRecord::Migration[7.2]
  def change
    create_table :post_daily_stats do |t|
      t.references :post, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.date :date, null: false
      t.integer :views, null: false, default: 0
      t.integer :unique_viewers, null: false, default: 0
      t.timestamps
    end
    add_index :post_daily_stats, %i[post_id date], unique: true
  end
end
