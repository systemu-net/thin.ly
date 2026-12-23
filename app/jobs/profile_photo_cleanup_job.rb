class ProfilePhotoCleanupJob
  include Sidekiq::Job

  def perform(key)
    return unless key.match?(%r{\Amedia/private/[a-f0-9]{48}/avatar\.webp\z})
    return if ProfilePhoto.exists?(storage_key: key)

    MediaStorage.backend.delete(key)
  end
end
