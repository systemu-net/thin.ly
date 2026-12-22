# Resume safety cases and deferred file deletions without a new provider check.
class MediaSafetyRecoveryJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 1

  def perform
    MediaSafetyCase.overdue.find_each { |incident| MediaProcessJob.perform_later(incident.media_asset_id) }
    MediaFileCleanup.find_each(&:attempt)
  end
end
