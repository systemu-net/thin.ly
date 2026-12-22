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
  KINDS = %w[image].freeze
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
  validates :content_type, inclusion: { in: IMAGE_TYPES.keys }
  validates :byte_size, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_IMAGE_BYTES }, on: :create

  before_validation :assign_token, on: :create
  before_destroy :record_file_cleanup

  scope :stale_uploads, ->(before = 1.day.ago) { where(status: %w[uploading failed]).where("created_at < ?", before) }
  # Photos a creator added in the composer but never posted. A page's cover
  # photo is never in a post, and stays.
  scope :never_posted, lambda { |before = 2.days.ago|
    where(post_id: nil).where.not(status: %w[uploading failed]).where("created_at < ?", before)
      .where.not(id: Profile.where.not(cover_media_asset_id: nil).select(:cover_media_asset_id))
  }

  def ready? = status == "ready"
  def held? = status == "held"
  def private? = visibility == "private"
  # The wide photo across the top of a creator's page (Profile#cover_media_asset).
  def cover? = Profile.exists?(cover_media_asset_id: id)

  # Where the eye goes, 0..1 from the top-left: the grid tile is cut around it
  # and the viewer keeps it in frame at the post's shape.
  def focal_x = crop.fetch("focal_x", 0.5).to_f.clamp(0.0, 1.0)
  def focal_y = crop.fetch("focal_y", 0.5).to_f.clamp(0.0, 1.0)

  def upload_key = "media/uploads/#{token}"
  def variant_key(name, prefix: visibility) = "media/#{prefix}/#{token}/#{name}.webp"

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

  def approve_held!(review)
    with_lock do
      next false unless held?

      update!(status: "ready", moderation: moderation.merge(review, "decision" => "allowed"))
      place_variants!(visibility)
    end
  end

  def api_json
    {
      id: id,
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
    # While held, only change the intended destination, never the keys.
    if held?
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

  def record_file_cleanup
    current = self.class.lock.select(:id, :token, :variants).find_by(id: id)
    return unless current

    MediaFileCleanup.create!(media_asset_id: id, upload_key: current.upload_key,
      variant_keys: current.variants.values.filter_map { |variant| variant["key"] })
  end
end
