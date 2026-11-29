# When a watched job last finished, kept in Redis so the web servers can see
# it too (JobsCheck, GET /up/jobs). Writing a beat never stops the job: if
# Redis is out, the check notices that on its own.
module JobHeartbeat
  # A beat older than this is gone, which the check reads as "no sign of a run".
  KEEP = 1.day

  module_function

  def beat!(name, at: Time.current)
    store&.setex(key(name), KEEP.to_i, at.to_i)
  rescue StandardError => e
    Rails.logger.warn("[JobHeartbeat] #{name}: #{e.class}: #{e.message}")
    nil
  end

  # When `name` last finished, or nil when there's no sign of it in the last
  # day. Raises when Redis can't be reached, so JobsCheck can say so.
  def last(name)
    value = store&.get(key(name))
    value && Time.zone.at(value.to_i)
  end

  def key(name) = "job_heartbeat:#{name}"

  # $redis is nil in the test environment unless a spec sets up FakeRedis.
  def store = defined?($redis) ? $redis : nil
end
