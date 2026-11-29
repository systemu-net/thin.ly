# Every 5 minutes: look at each customer domain whose next check is due —
# often while a new one waits for DNS, every few hours once it is live (to
# catch a removed record before customers do). See CustomDomains::Check.
class CustomDomainsCheckJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 0

  BATCH = 200

  def perform
    due = CustomDomain.where(next_check_at: ..Time.current).order(:next_check_at).limit(BATCH)
    due.each do |domain|
      CustomDomains::Check.call(domain)
    rescue StandardError => e
      Rails.logger.warn("[CustomDomains] check of #{domain.hostname} failed: #{e.class}: #{e.message}")
    end
  end
end
