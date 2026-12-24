# == Schema Information
#
# Table name: media_assets
#
#  id             :bigint           not null, primary key
#  alt_text       :text
#  byte_size      :bigint           not null
#  content_type   :string           not null
#  crop           :jsonb            not null
#  dominant_color :string
#  error          :string
#  height         :integer
#  kind           :string           default("image"), not null
#  moderation     :jsonb            not null
#  placeholder    :text
#  position       :integer          default(0), not null
#  processed_at   :datetime
#  status         :string           default("uploading"), not null
#  token          :string           not null
#  uploaded_at    :datetime
#  variants       :jsonb            not null
#  visibility     :string           default("public"), not null
#  width          :integer
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  post_id        :bigint
#  user_id        :bigint           not null
#
# Indexes
#
#  index_media_assets_on_post_id_and_position    (post_id,position)
#  index_media_assets_on_status_and_created_at   (status,created_at)
#  index_media_assets_on_token                   (token) UNIQUE
#  index_media_assets_on_user_id_and_created_at  (user_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (post_id => posts.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
class MediaAsset < ApplicationRecord
  KINDS = %w[image video].freeze
  VIDEO_TYPE = "video/mp4".freeze
  MAX_VIDEO_BYTES = 100.megabytes
  MAX_VIDEO_SECONDS = 90
  STATUSES = %w[uploading uploaded processing ready held failed].freeze
  VISIBILITIES = %w[public private].freeze
  # What the browser may send, and the reader ImageMagick should use for it.
  IMAGE_TYPES = {
    "image/jpeg" => "jpeg", "image/png" => "png", "image/webp" => "webp",
    "image/gif" => "gif", "image/heic" => "heic", "image/heif" => "heic"
  }.freeze
  MAX_IMAGE_BYTES = 25.megabytes
  # Widths made for every photo (never wider than the photo itself, except
  # the smallest, so there is always one).
  WIDTHS = [ 320, 640, 1080, 1440 ].freeze
  # The grid tile: portrait 4:5.
  GRID = [ 640, 800 ].freeze
  # 24 base-36 characters ≈ 124 bits: a key nobody can guess.
  TOKEN_LENGTH = 24

  ALT_TEXT_LIMIT = 500
  # Uploads and photos brought in from links, together, per person.
  UPLOADS_PER_HOUR = 120

  # One more photo this hour (RequestThrottle).
  def self.upload_allowed?(user)
    RequestThrottle.allow?("media:create:#{user.id}", limit: UPLOADS_PER_HOUR, period: 1.hour.to_i)
  end

  # Serialize duplicate Sidekiq deliveries without an open DB transaction
  # around image processing or provider calls.
  def self.with_processing_lock(id)
    uncached do
      connection_pool.with_connection do |db|
        key = db.quote("media_process:#{id}")
        next unless db.select_value("SELECT pg_try_advisory_lock(hashtext(#{key}))")

        begin
          yield
        ensure
          db.select_value("SELECT pg_advisory_unlock(hashtext(#{key}))")
        end
      end
    end
  end

  belongs_to :user
  # The post it's in, once the creator posts it (phase 2).
  belongs_to :post, optional: true, inverse_of: :photos

  validates :kind, inclusion: { in: KINDS }
  validates :alt_text, length: { maximum: ALT_TEXT_LIMIT }
  validates :status, inclusion: { in: STATUSES }
  validates :visibility, inclusion: { in: VISIBILITIES }
  validates :content_type, inclusion: { in: IMAGE_TYPES.keys }, unless: :video?
  validates :content_type, inclusion: { in: [ VIDEO_TYPE ] }, if: :video?
  validates :byte_size, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: :size_limit }, on: :create

  before_validation :assign_token, on: :create
  before_create :record_pilot_policy, if: -> { ChildSafety.pilot_mode }
  # Commit the cleanup with either type of approval, never before it.
  after_update :queue_approved_original, if: -> { saved_change_to_status? && ready? && pilot? }
  before_destroy :record_file_cleanup

  scope :stale_uploads, ->(before = 1.day.ago) { where(status: %w[uploading failed]).where("created_at < ?", before) }
  # Photos a creator added in the composer but never posted. A page's cover
  # photo is never in a post, and stays.
  scope :never_posted, lambda { |before = 2.days.ago|
    where(post_id: nil).where.not(status: %w[uploading failed]).where("created_at < ?", before)
      .where("status != 'held' OR moderation->>'review_mode' IS NULL")
      .where.not(id: Profile.where.not(cover_media_asset_id: nil).select(:cover_media_asset_id))
  }

  def video? = kind == "video"
  def size_limit = video? ? MAX_VIDEO_BYTES : MAX_IMAGE_BYTES
  def duration_ms = variants.dig("playback", "duration_ms")
  def ready? = status == "ready"
  def held? = status == "held"
  def pilot? = moderation["review_mode"].present?
  def auto_pilot? = ChildSafety::AUTO_PILOT_MODES.include?(moderation["review_mode"])
  def manual_review? = moderation["review_mode"] == "manual_review"
  def private? = visibility == "private"
  # The wide photo across the top of a creator's page (Profile#cover_media_asset).
  def cover? = Profile.exists?(cover_media_asset_id: id)

  # A queued pilot upload must never graduate to automatic approval on a
  # worker running a different configuration.
  def processing_allowed?
    return false if ChildSafety.creator_launch? && moderation["launch_reviewer_id"] != ChildSafety.launch_reviewer_id
    return false unless moderation["review_mode"] == ChildSafety.pilot_mode

    video? ? MediaStorage.video_uploads_enabled?(user) : MediaStorage.photo_uploads_enabled?(user)
  end

  # A skipped match check is valid only for a photo admitted under that policy.
  def valid_safety_decision?(decision)
    case moderation["review_mode"]
    when *ChildSafety::REKOGNITION_ONLY_MODES then decision == "not_run"
    when "manual_review" then decision == "manual_review"
    when nil, *ChildSafety::HIVE_PILOT_MODES then %w[clear hold].include?(decision)
    else false
    end
  end

  # Called under the asset lock just before placement. Serialize with grant
  # changes, without holding the creator's row during either provider call.
  def trusted_for_release?
    return false unless auto_pilot? && moderation["auto_eligible"] == true

    MediaStorage.auto_eligible?(user, lock: true)
  end

  # Where the eye goes, 0..1 from the top-left: the grid tile is cut around it
  # and the viewer keeps it in frame at the post's shape.
  def focal_x = crop.fetch("focal_x", 0.5).to_f.clamp(0.0, 1.0)
  def focal_y = crop.fetch("focal_y", 0.5).to_f.clamp(0.0, 1.0)

  def upload_key = "media/uploads/#{token}"
  def variant_key(name, prefix: visibility) = "media/#{prefix}/#{token}/#{name}.#{name == 'playback' ? 'mp4' : 'webp'}"

  # The address of one size, or nil before it exists. Private photos get a
  # short-lived signed address.
  def url(name = "w1080", expires_in: 1.hour)
    return unless ready?

    key = variants.dig(name.to_s, "key")
    return nil unless key

    private? ? MediaStorage.backend.private_url(key, expires_in: expires_in) : MediaStorage.backend.public_url(key)
  end

  # Smallest size at least `width` wide, for `src`; `srcset` lists them all.
  def srcset
    WIDTHS.filter_map do |width|
      variant = variants["w#{width}"]
      "#{url("w#{width}")} #{variant['width']}w" if variant
    end.join(", ")
  end

  # Moves every size to public or private keys, deleting the old copies. A
  # photo going private also has its public addresses dropped from the CDN,
  # where they'd otherwise stay cached for a year.
  def move_to!(target)
    raise ArgumentError, "Unknown visibility: #{target}" unless VISIBILITIES.include?(target)

    # Approval may have replaced all the keys since the composer loaded us.
    with_lock { place_variants!(target) }
  end

  def self.reviewable_by(reviewer)
    return none unless reviewer.admin?

    queue = where(status: "held").where.not(user_id: reviewer.id)
    if ChildSafety.creator_launch?
      return none unless ChildSafety.launch_reviewer?(reviewer)

      return queue.where("moderation @> ?", { review_mode: "creator_launch", launch_reviewer_id: reviewer.id }.to_json)
    end

    # A provider switch must not delegate the launch queue to new responders.
    queue = queue.where("moderation->>'review_mode' IS DISTINCT FROM 'creator_launch'")
    return queue if ChildSafety.responder_ids.include?(reviewer.id)

    queue.where("moderation->>'review_mode' IS NULL")
  end

  def review!(decision, reviewer:)
    with_lock do
      next false unless held? && self.class.reviewable_by(reviewer).exists?(id: id)

      audit = moderation.merge("reviewed_by" => reviewer.id, "reviewed_at" => Time.current.iso8601)
      case decision
      when "allow"
        next false if video? && (!processing_allowed? || !variants.dig("playback", "key"))
        next false if pilot? && (!processing_allowed? || !%w[ok hold].include?(moderation["rekognition_decision"]))
        next false if pilot? && !valid_safety_decision?(moderation["child_safety_decision"])

        update!(status: "ready", moderation: audit.merge("decision" => "allowed"))
        place_variants!(visibility)
      when "remove", "escalate"
        if decision == "escalate"
          next false unless pilot?

          MediaSafetyCase.open!(self, ChildSafety::Signal.new(:manual, "admin-#{reviewer.id}"))
        end
        keys = variants.values.filter_map { |variant| variant["key"] }
        update!(status: "failed", error: "This #{video? ? 'video' : 'photo'} can't be posted on thin.ly.",
                moderation: audit.merge("decision" => decision == "remove" ? "removed" : "escalated"),
                variants: {}, placeholder: nil, dominant_color: nil)
        queue_cleanup(keys)
      else
        raise ArgumentError, "Unknown photo decision"
      end
      true
    end
  end

  def api_json
    {
      id: id,
      kind: kind,
      duration_ms: duration_ms,
      status: status,
      visibility: visibility,
      width: width,
      height: height,
      dominant_color: ready? ? dominant_color : nil,
      placeholder: ready? ? placeholder : nil,
      alt_text: alt_text,
      focal_x: focal_x,
      focal_y: focal_y,
      error: error,
      urls: ready? ? variants.keys.index_with { |name| url(name) } : {},
      srcset: ready? ? srcset : nil
    }
  end

  private

  def place_variants!(target)
    # A draft can change the intended audience, but only approved files move.
    unless ready?
      update!(visibility: target) if visibility != target
      return self
    end
    return self if visibility == target && variants.values.all? { |v| v["key"].start_with?("media/#{target}/") }

    storage = MediaStorage.backend
    cache = target == "private" ? MediaPipeline::CACHE_PRIVATE : MediaPipeline::CACHE_FOREVER
    old_keys = []
    moved = variants.to_h do |name, variant|
      old_key = variant["key"]
      next [ name, variant ] if old_key.start_with?("media/#{target}/")

      new_key = "media/#{target}/#{token}/#{File.basename(old_key)}"
      storage.copy(old_key, new_key, cache_control: cache)
      old_keys << old_key
      [ name, variant.merge("key" => new_key) ]
    end
    update!(visibility: target, variants: moved)
    storage.delete(*old_keys) if old_keys.any?
    storage.invalidate(old_keys) if target == "private"
    self
  end

  def assign_token
    self.token ||= SecureRandom.base36(TOKEN_LENGTH)
  end

  def record_pilot_policy
    moderation["review_mode"] = ChildSafety.pilot_mode
    moderation["launch_reviewer_id"] = ChildSafety.launch_reviewer_id if ChildSafety.creator_launch?
    # Trust granted later must not promote an earlier upload.
    moderation["auto_eligible"] = MediaStorage.auto_eligible?(user) if auto_pilot?
  end

  def queue_approved_original
    queue_cleanup([])
  end

  def record_file_cleanup
    current = self.class.lock.select(:id, :token, :variants).find_by(id: id)
    return unless current

    queue_cleanup(current.variants.values.filter_map { |variant| variant["key"] })
  end

  # Review may already have queued the original for deletion. Replace that
  # task atomically so a retry for the old row can't erase the new work.
  def queue_cleanup(keys)
    if (pending = MediaFileCleanup.lock.find_by(media_asset_id: id))
      keys |= pending.variant_keys
      pending.delete
    end
    MediaFileCleanup.create!(media_asset_id: id, upload_key: upload_key, variant_keys: keys)
  end
end
