# Makes the sizes for one uploaded photo (MediaPipeline), then lets a draft
# that was waiting for it go out at its time (PendingSchedule). A photo that
# isn't readable is marked failed by the pipeline itself; storage, network or
# database trouble raises here, and Sidekiq retries.
#
# The two steps are retried apart. A retry finds the photo already made and
# skips the pipeline, but always runs the scheduling step again. That step
# changes nothing once the post has gone out, and keeps the post's waiting
# request until it succeeds, so trouble there never strands a post in drafts.
class MediaProcessJob < ApplicationJob
  queue_as :default

  # No Sidekiq worker runs in local development, so photos are processed in
  # the web process there and the composer works on its own. Nothing else
  # changes: only this job, only in development.
  self.queue_adapter = :async if Rails.env.development?

  def perform(asset_id)
    asset = MediaAsset.find_by(id: asset_id)
    return unless asset

    MediaPipeline.new(asset).call if %w[uploaded processing].include?(asset.status)
    PendingSchedule.photo_settled(asset)
  end
end
