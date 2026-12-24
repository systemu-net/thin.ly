class AddVideoCountsToPostDailyStats < ActiveRecord::Migration[8.1]
  def change
    add_column :post_daily_stats, :video_plays, :integer, default: 0, null: false
    add_column :post_daily_stats, :video_completions, :integer, default: 0, null: false
  end
end
