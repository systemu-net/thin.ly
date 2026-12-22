# Repairs interrupted alerts and evidence writes, including after a worker
# restart. Only durable case IDs are retried, never a new provider check.
class MediaSafetyRecoveryJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 1

  def perform
    MediaSafetyCase.overdue.find_each { |incident| MediaProcessJob.perform_later(incident.media_asset_id) }
  end
end
