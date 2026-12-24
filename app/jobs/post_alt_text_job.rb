# Fills in alt text for photos posted without any (CREATOR_PAGES.md §12:
# every photo has alt text). The composer suggests it as photos arrive; this
# catches the rest, such as a post published before the suggestion came back.
# Words a creator wrote are never replaced.
class PostAltTextJob < ApplicationJob
  queue_as :default

  def perform(post_id)
    post = Post.find_by(id: post_id)
    return unless post && PostCopilot.configured?

    missing = post.photos.select { |photo| !photo.video? && photo.ready? && photo.alt_text.blank? }
    return if missing.empty?

    PostCopilot.new(user: post.user).describe(missing).each do |asset_id, text|
      MediaAsset.where(id: asset_id, post_id: post.id).where(alt_text: [ nil, "" ]).update_all(alt_text: text, updated_at: Time.current)
    end
  rescue PostCopilot::Unavailable => e
    Rails.logger.info("[PostAltTextJob] post #{post_id}: #{e.message}")
  end
end
