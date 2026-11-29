# A small fixed-window counter on Redis for the handful of endpoints that do
# real work for callers we cannot bill: the public plan preview fetching a
# stranger's URL, the conversion beacon.
#
#   RequestThrottle.allow?("inspect:ip:1.2.3.4", limit: 6, period: 60)
#
# Fails CLOSED: if Redis is unreachable the answer is "no", because the
# endpoints behind this are the ones worth abusing. The exception is the test
# environment, which has no Redis at all ($redis is nil there) and is allowed.
module RequestThrottle
  module_function

  def allow?(key, limit:, period:)
    redis = defined?($redis) ? $redis : nil
    return Rails.env.test? if redis.nil?

    bucket = "throttle:#{key}:#{Time.now.to_i / period}"
    count = redis.incrby(bucket, 1)
    redis.expire(bucket, period * 2) if count == 1
    count <= limit
  rescue StandardError => e
    Rails.logger.warn("[RequestThrottle] #{e.class}: #{e.message}")
    false
  end
end
