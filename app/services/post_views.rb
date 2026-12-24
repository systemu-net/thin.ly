# Counts a view of a post (CREATOR_PAGES.md §8): one row per post per day,
# never a row per view. Unique viewers come from a Redis HyperLogLog per post
# per day, fed a short hash of the visitor, so nothing about who looked is
# stored anywhere.
#
# The day's row keeps the HyperLogLog's own estimate (PFCOUNT). PFADD only says
# whether a register changed, which stops happening for many new visitors as
# traffic grows, so adding 1 when it did would undercount.
module PostViews
  module_function

  KEY_TTL = 2.days.to_i

  # Accept each play once and only count completions of a matching start.
  # No user identity is stored; the browser generates a fresh id per replay.
  def record_playback(post, video, session_id, event)
    return unless defined?($redis) && $redis

    key = "video:play:#{video.id}:#{session_id}"
    if event == "play"
      return unless $redis.incrby(key, 1) == 1

      $redis.expire(key, 1.hour.to_i)
      $redis.setex("#{key}:active", 1.hour.to_i, "1")
    else
      return unless $redis.getdel("#{key}:active")
    end
    PostDailyStat.add_playback!(post, event)
  rescue Redis::BaseError => e
    Rails.logger.warn("[PostViews] playback unavailable: #{e.class}")
  end

  def record(post, visitor:)
    PostDailyStat.add_view!(post, unique_viewers: unique_viewers_today(post, visitor))
  end

  # How many distinct visitors the post has had today, this one included.
  # nil when Redis can't say; the day's count then stays as it was.
  def unique_viewers_today(post, visitor)
    redis = defined?($redis) ? $redis : nil
    return nil if redis.nil?

    key = "post:viewers:#{post.id}:#{Date.current.iso8601}"
    redis.pfadd(key, Digest::SHA256.hexdigest(visitor.to_s).first(16))
    redis.expire(key, KEY_TTL)
    redis.pfcount(key).to_i
  rescue StandardError => e
    Rails.logger.warn("[PostViews] #{e.class}: #{e.message}")
    nil
  end
end
