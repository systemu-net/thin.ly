# How many posts one API key can make in an hour, over REST or MCP. The
# composer in the browser never comes near it and isn't counted. A request
# signed in some other way (MCP with a session token) counts against its
# person instead.
module PostThrottle
  PER_HOUR = 60
  PERIOD = 1.hour.to_i
  MESSAGE = "That's a lot of posts in an hour. Give it a little while.".freeze

  module_function

  def allow?(user:, api_key: nil)
    who = api_key ? "key:#{api_key.id}" : "user:#{user.id}"
    RequestThrottle.allow?("posts:create:#{who}", limit: PER_HOUR, period: PERIOD)
  end

  # Seconds until the count starts again (RequestThrottle's windows are fixed).
  def retry_after(now = Time.now) = PERIOD - (now.to_i % PERIOD)
end
