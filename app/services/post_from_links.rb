# A photo post made from links to its photos, for MCP's create_post. Each
# photo is brought in (MediaImport, counted like an upload), then it waits up
# to READY_WAIT for their sizes and saves the post:
#
#   :scheduled  photos ready, and a time was given
#   :draft      no time was given (the photos may still be being prepared)
#   :waiting    a time was given but the photos weren't ready in time: a draft
#               that schedules itself once they are (PendingSchedule)
#   :held       the same, while a photo waits for a review
#
#   result = PostFromLinks.call(profile: profile, photo_urls: ["https://…/a.jpg"], caption: "…",
#                               alt_texts: ["A blue cup"], scheduled_at: 2.days.from_now)
#   result.post     # => the Post
#   result.outcome  # => :scheduled
#
# Anything that goes wrong raises PostFromLinks::Error with a message that can
# be shown as is, and leaves nothing behind: photos already brought in are
# deleted.
class PostFromLinks
  class Error < StandardError; end

  Result = Data.define(:post, :outcome)

  READY_WAIT = 25 # seconds
  POLL_EVERY = 0.5

  def self.call(**) = new(**).call

  def initialize(profile:, photo_urls:, caption:, alt_texts: [], scheduled_at: nil)
    @profile = profile
    @user = profile.user
    @urls = Array(photo_urls).map { |url| url.to_s.strip }.compact_blank
    @caption = caption.to_s
    @alt_texts = Array(alt_texts).map { |text| text.is_a?(String) ? text : nil }
    @scheduled_at = scheduled_at
    @assets = []
  end

  # What can be told before any photo is fetched.
  def validate!
    raise Error, "Add at least one photo link: posts are photo posts." if urls.empty?
    raise Error, "A post can have up to #{Post::MAX_PHOTOS} photos." if urls.size > Post::MAX_PHOTOS
    raise Error, "Write a caption for the post." if caption.strip.empty?
    raise Error, "A caption can be up to #{ActiveSupport::NumberHelper.number_to_delimited(Post::CAPTION_LIMIT)} characters." if caption.length > Post::CAPTION_LIMIT

    self
  end

  def call
    validate!
    import_photos
    wait_for_photos
    failed = assets.index { |asset| asset.status == "failed" }
    raise Error, "Photo #{failed + 1} couldn't be used: #{assets[failed].error || 'we could not read it.'}" if failed

    post = save_post
    outcome = outcome_for(post)
    Result.new(post: post, outcome: outcome)
  rescue PostComposer::Invalid => e
    discard_photos
    raise Error, e.message
  rescue StandardError
    discard_photos
    raise
  end

  private

  attr_reader :profile, :user, :urls, :caption, :alt_texts, :scheduled_at, :assets

  def import_photos
    urls.each_with_index do |url, index|
      raise Error, "That's a lot of photos in an hour. Give it a little while." unless MediaAsset.upload_allowed?(user)

      assets << MediaImport.call(user: user, url: url, alt_text: alt_texts[index])
    rescue MediaImport::Error => e
      raise Error, urls.size > 1 ? "Photo #{index + 1}: #{e.message}" : e.message
    end
  end

  # The sizes are made in the background (MediaProcessJob); in tests, at once.
  def wait_for_photos
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + READY_WAIT
    ids = assets.map(&:id)
    MediaAsset.uncached do
      while MediaAsset.where(id: ids, status: %w[uploaded processing]).exists?
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep POLL_EVERY
      end
    end
    assets.each(&:reload)
  end

  def save_post
    post = profile.posts.new(user: user)
    params = { caption: caption, photo_ids: assets.map(&:id) }
    if scheduled_at && assets.all?(&:ready?)
      params.merge!(status: "scheduled", scheduled_at: scheduled_at.iso8601)
    else
      params[:status] = "draft"
      post.schedule_when_ready_at = scheduled_at
    end
    PostComposer.new(post, user: user).call(params)
    post
  end

  def outcome_for(post)
    # A photo may have finished between the last look and the post being
    # saved, before it was part of the post; look once more.
    PendingSchedule.attempt(post) if post.schedule_when_ready_at
    post.reload
    return :scheduled if post.scheduled?
    return :draft unless post.schedule_when_ready_at

    post.photos.any?(&:held?) ? :held : :waiting
  end

  # Only photos that didn't end up in a post.
  def discard_photos
    MediaAsset.where(id: assets.map(&:id), post_id: nil).find_each(&:destroy)
  end
end
