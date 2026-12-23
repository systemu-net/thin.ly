# Only replaced avatars live here. The current one still belongs to User.
class ProfilePhoto < ApplicationRecord
  StorageError = Class.new(StandardError)

  belongs_to :user
  after_destroy_commit :remove_file
  after_rollback :remove_file, on: :create

  # Copy only the processed avatar, never the raw upload or its EXIF data.
  # The caller holds the user row lock until the new avatar has been stored.
  def self.archive!(previous)
    file = previous.avatar.file
    return unless file&.exists?
    raise StorageError unless MediaStorage.configured?

    bytes = file.read
    raise StorageError if bytes.blank?

    key = "media/private/#{SecureRandom.hex(24)}/avatar.webp"
    create!(user_id: previous.id, storage_key: key, uploaded_at: previous.avatar_uploaded_at)
    Tempfile.create("profile-photo", binmode: true) do |copy|
      copy.write(bytes)
      copy.flush
      MediaStorage.backend.upload(key, copy.path, content_type: "image/webp", cache_control: "private, no-store")
    end
  rescue StandardError => e
    Rails.logger.error("[profile photo] archive failed for user #{previous.id}: #{e.class}")
    raise StorageError
  end

  def url
    MediaStorage.backend.private_url(storage_key, expires_in: 15.minutes)
  end

  private

  def remove_file
    MediaStorage.backend.delete(storage_key)
  rescue StandardError => e
    Rails.logger.warn("[profile photo #{id}] cleanup deferred: #{e.class}")
    ProfilePhotoCleanupJob.perform_async(storage_key)
  end
end
