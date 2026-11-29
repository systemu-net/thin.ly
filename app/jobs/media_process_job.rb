# Makes the sizes for one uploaded photo (MediaPipeline). A photo that isn't
# readable is marked failed by the pipeline itself; only storage or network
# trouble raises here, and Sidekiq retries those.
class MediaProcessJob < ApplicationJob
  queue_as :default

  # No Sidekiq worker runs in local development, so photos are processed in
  # the web process there and the composer works on its own. Nothing else
  # changes: only this job, only in development.
  self.queue_adapter = :async if Rails.env.development?

  def perform(asset_id)
    asset = MediaAsset.find_by(id: asset_id)
    return unless asset && %w[uploaded processing].include?(asset.status)

    MediaPipeline.new(asset).call
    schedule_waiting_post(asset)
  end

  private

  # A draft waiting for this photo to go out at its time (PendingSchedule).
  # The photo is done either way, so trouble here doesn't retry the job.
  def schedule_waiting_post(asset)
    PendingSchedule.photo_settled(asset)
  rescue StandardError => e
    Rails.logger.error("[MediaProcessJob] scheduling the post for photo #{asset.id}: #{e.class}: #{e.message}")
  end
end
