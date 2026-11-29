# Whether background jobs are keeping up, for GET /up/jobs. An uptime monitor
# asks every few minutes and tells someone when the answer isn't 200.
#
#   publisher        Sidekiq finished PublishDuePostsJob, which runs every
#                    minute, within BEHIND_AFTER. It's the sign that Sidekiq is
#                    running jobs at all: the beats stop when Sidekiq or Redis
#                    is down, when every worker is stuck, or when the publisher
#                    keeps failing.
#   scheduled_posts  No scheduled post is still waiting more than BEHIND_AFTER
#                    past its time.
#
# The web servers answer this themselves, from Redis and Postgres, so it works
# while Sidekiq doesn't. BEHIND_AFTER leaves room for a deploy, which stops
# Sidekiq for a minute or two. The answer says how far behind things are and
# names no one.
class JobsCheck
  BEHIND_AFTER = 5.minutes
  PUBLISHER = :publish_due_posts

  def self.call(now: Time.current) = new(now).call

  def initialize(now)
    @now = now
  end

  def call
    checks = { publisher: publisher, scheduled_posts: scheduled_posts }
    {
      status: checks.values.all? { |check| check[:ok] } ? "ok" : "behind",
      checked_at: @now.utc.iso8601,
      checks: checks
    }
  end

  private

  def publisher
    last = JobHeartbeat.last(PUBLISHER)
    return { ok: false, last_run_at: nil, problem: "No sign of Sidekiq running the post publisher in the last day." } unless last
    return { ok: true, last_run_at: last.utc.iso8601 } if last >= @now - BEHIND_AFTER

    ago = ActionController::Base.helpers.distance_of_time_in_words(last, @now)
    { ok: false, last_run_at: last.utc.iso8601, problem: "Sidekiq last ran the post publisher #{ago} ago." }
  rescue Redis::BaseError, RedisClient::Error => e
    Rails.logger.warn("[JobsCheck] Redis: #{e.class}: #{e.message}")
    { ok: false, last_run_at: nil, problem: "Can't reach Redis, so no jobs can run." }
  end

  def scheduled_posts
    late = Post.due(@now - BEHIND_AFTER).count
    return { ok: true, late: 0 } if late.zero?

    waiting = late == 1 ? "scheduled post is still waiting" : "scheduled posts are still waiting"
    { ok: false, late: late,
      problem: "#{late} #{waiting} more than #{BEHIND_AFTER.inspect} past #{late == 1 ? "its" : "their"} time." }
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.warn("[JobsCheck] database: #{e.class}: #{e.message}")
    { ok: false, late: nil, problem: "Can't reach the database." }
  end
end
