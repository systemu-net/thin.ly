# Daily (config/schedule.yml): photos started but never finished (the browser
# closed mid-upload) or that failed, after a day; and photos added in the
# composer but never posted, after two days. Their rows and any files go.
class MediaCleanupJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 1

  def perform
    MediaAsset.stale_uploads.find_each(&:destroy)
    MediaAsset.never_posted.find_each(&:destroy)
  end
end
