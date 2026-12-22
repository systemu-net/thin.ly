# Created in the asset's deletion transaction. Busy locks, worker crashes and
# storage failures leave a durable record for MediaSafetyRecoveryJob.
class MediaFileCleanup < ApplicationRecord
  after_create_commit :attempt

  def attempt
    return unless MediaStorage.configured?

    MediaAsset.with_processing_lock(media_asset_id) do
      keys = variant_keys.dup
      # A check in flight during deletion may have opened a case since then.
      # Only the case's preservation workflow may delete its original.
      keys << upload_key unless MediaSafetyCase.exists?(media_asset_id: media_asset_id)
      MediaStorage.backend.delete(*keys) if keys.any?
      delete
    end
  rescue StandardError => e
    Rails.logger.warn("[media #{media_asset_id}] cleanup deferred: #{e.class}")
  end
end
