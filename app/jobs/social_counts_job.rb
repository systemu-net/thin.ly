# Nightly (config/schedule.yml): likes, saves, comments and followers counted
# again from the rows, in case any counter drifted (SocialCounts).
class SocialCountsJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 1

  def perform
    fixed = SocialCounts.refresh_all!
    Rails.logger.info("[SocialCountsJob] put #{fixed} counts right") if fixed.positive?
  end
end
