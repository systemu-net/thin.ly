# == Schema Information
#
# Table name: post_daily_stats
#
#  id             :bigint           not null, primary key
#  date           :date             not null
#  unique_viewers :integer          default(0), not null
#  views          :integer          default(0), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  post_id        :bigint           not null
#
# Indexes
#
#  index_post_daily_stats_on_post_id_and_date  (post_id,date) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (post_id => posts.id) ON DELETE => cascade
#
class PostDailyStat < ApplicationRecord
  belongs_to :post

  # Adds a view to today's row, making the row if this is the first.
  def self.add_view!(post, unique:, on: Date.current)
    now = Time.current
    upsert_all(
      [ { post_id: post.id, date: on, views: 1, unique_viewers: unique ? 1 : 0, created_at: now, updated_at: now } ],
      unique_by: %i[post_id date],
      on_duplicate: Arel.sql(
        "views = post_daily_stats.views + 1, " \
        "unique_viewers = post_daily_stats.unique_viewers + EXCLUDED.unique_viewers, " \
        "updated_at = EXCLUDED.updated_at"
      )
    )
  end
end
