# Created in the asset's deletion transaction. Busy locks, worker crashes and
# storage failures leave a durable record for MediaSafetyRecoveryJob.
# == Schema Information
#
# Table name: media_file_cleanups
#
#  id             :bigint           not null, primary key
#  upload_key     :string           not null
#  variant_keys   :string           default([]), not null, is an Array
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  media_asset_id :bigint           not null
#
# Indexes
#
#  index_media_file_cleanups_on_media_asset_id  (media_asset_id) UNIQUE
#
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
