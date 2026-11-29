# Counts a view of a post (CREATOR_PAGES.md §8): one row per post per day,
# never a row per view. Unique viewers come from a Redis HyperLogLog per post
# per day, fed a short hash of the visitor, so nothing about who looked is
# stored anywhere.
module PostViews
  module_function

  KEY_TTL = 2.days.to_i

  def record(post, visitor:)
    PostDailyStat.add_view!(post, unique: first_today?(post, visitor))
  end

  def first_today?(post, visitor)
    redis = defined?($redis) ? $redis : nil
    return true if redis.nil?

    key = "post:viewers:#{post.id}:#{Date.current.iso8601}"
    added = redis.pfadd(key, Digest::SHA256.hexdigest(visitor.to_s).first(16))
    redis.expire(key, KEY_TTL) if added
    added ? true : false
  rescue StandardError => e
    Rails.logger.warn("[PostViews] #{e.class}: #{e.message}")
    false
  end
end
