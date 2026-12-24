# One shared allowance for all web processes, workers and operator checks.
class RekognitionUsage < ApplicationRecord
  class Exhausted < ChildSafety::Unavailable; end

  PAUSED = "Photo and video uploads are temporarily paused. Please try again later.".freeze
  # DetectModerationLabels in us-east-1, before credits or volume discounts.
  ATTEMPTS_PER_USD = 1_000
  MONTH_SQL = "date_trunc('month', statement_timestamp() AT TIME ZONE 'UTC')::date".freeze

  def self.attempt_limit
    dollars = ENV.fetch("REKOGNITION_MONTHLY_BUDGET_USD", "1000")
    return 0 unless dollars.match?(/\A[0-9]{1,9}\z/)

    dollars.to_i * ATTEMPTS_PER_USD
  end

  def self.used
    uncached { where("month = #{MONTH_SQL}").pick(:attempts) || 0 }
  end

  def self.available?(count = 1)
    used + count <= attempt_limit
  end

  # Only the conditional write authorizes a call. Commit before contacting AWS,
  # even if the response times out or a later step in the job fails.
  def self.reserve!
    limit = attempt_limit
    raise Exhausted, PAUSED if limit.zero?
    raise ChildSafety::Unavailable, "Cannot reserve a scan inside a transaction" if current_transaction.open?

    result = connection_pool.with_connection do |db|
      db.exec_query(<<~SQL)
        INSERT INTO rekognition_usages (month, attempts) VALUES (#{MONTH_SQL}, 1)
        ON CONFLICT (month) DO UPDATE SET attempts = rekognition_usages.attempts + 1
          WHERE rekognition_usages.attempts < #{limit}
        RETURNING attempts
      SQL
    end
    raise Exhausted, PAUSED if result.empty?

    attempts = result.rows.first.first
    Rails.logger.warn("[Rekognition] monthly scan limit reached (#{limit})") if attempts == limit
  end
end
