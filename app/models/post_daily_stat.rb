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

  def self.add_playback!(post, event)
    column = { "play" => :video_plays, "complete" => :video_completions }.fetch(event)
    upsert_all(
      [ { post_id: post.id, date: Date.current, column => 1 } ],
      unique_by: %i[post_id date],
      on_duplicate: Arel.sql("#{column} = post_daily_stats.#{column} + 1, updated_at = EXCLUDED.updated_at")
    )
  end

  # Adds a view to today's row, making the row if this is the first.
  #
  # `unique_viewers` is the day's count of distinct viewers so far (PostViews,
  # from a HyperLogLog), or nil when that's unknown. The row keeps the largest
  # count it has been given: an estimate can wobble down by one, and nil leaves
  # it as it was. A new row starts at one viewer at least.
  def self.add_view!(post, unique_viewers:, on: Date.current)
    now = Time.current
    incoming = unique_viewers.nil? ? "post_daily_stats.unique_viewers" : "EXCLUDED.unique_viewers"
    upsert_all(
      [ { post_id: post.id, date: on, views: 1, unique_viewers: [ unique_viewers.to_i, 1 ].max, created_at: now, updated_at: now } ],
      unique_by: %i[post_id date],
      on_duplicate: Arel.sql(
        "views = post_daily_stats.views + 1, " \
        "unique_viewers = GREATEST(post_daily_stats.unique_viewers, #{incoming}), " \
        "updated_at = EXCLUDED.updated_at"
      )
    )
  end
end
