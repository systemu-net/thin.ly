# == Schema Information
#
# Table name: profiles
#
#  id                      :bigint           not null, primary key
#  accent                  :string           default("violet"), not null
#  bio                     :text
#  display_name            :string
#  features                :jsonb            not null
#  followers_count         :integer          default(0), not null
#  following_count         :integer          default(0), not null
#  handle                  :string           not null
#  hidden_words            :jsonb            not null
#  hide_offensive_comments :boolean          default(TRUE), not null
#  location                :string
#  privacy                 :jsonb            not null
#  published_at            :datetime
#  social_order            :jsonb            not null
#  socials                 :jsonb            not null
#  verified                :boolean          default(FALSE), not null
#  website                 :string
#  created_at              :datetime         not null
#  updated_at              :datetime         not null
#  cover_media_asset_id    :bigint
#  user_id                 :bigint           not null
#
# Indexes
#
#  index_profiles_on_cover_media_asset_id  (cover_media_asset_id)
#  index_profiles_on_display_name_trgm     (lower((COALESCE(display_name, ''::character varying))::text) gin_trgm_ops) USING gin
#  index_profiles_on_handle_trgm           (lower((handle)::text) gin_trgm_ops) USING gin
#  index_profiles_on_lower_handle          (lower((handle)::text)) UNIQUE
#  index_profiles_on_user_id               (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (cover_media_asset_id => media_assets.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id)
#
class Profile < ApplicationRecord
  HANDLE_FORMAT = /\A[a-z0-9_.-]+\z/
  ACCENTS = %w[violet mint coral peach lilac sun sky].freeze
  # Persisted social platforms. Keep in sync with the frontend platform list
  # (onetime/src/components/profile/socialPlatforms.tsx).
  SOCIAL_KEYS = %w[
    instagram x tiktok facebook linkedin youtube spotify threads bluesky
    mastodon substack discord telegram github email website
  ].freeze

  # App routes / product words that must ALWAYS be reserved (defence-in-depth
  # against route collisions, even if the blocklist file is edited or missing).
  CORE_RESERVED_HANDLES = %w[
    api app www admin settings login logout signin signup register
    dashboard profile profiles user users me pages page links link qr qrcode
    campaigns analytics governance new edit about pricing terms privacy cookies
    legal billing checkout thin thinly
  ].freeze

  # The full blocklist: the core routes above, plus the curated + vendored
  # blocklist in config/reserved_handles.txt (system words, roles, RFC mailboxes,
  # brands/trademarks). Comments (#) and blank lines are ignored. Loaded once at
  # boot into a Set for O(1) lookups. See that file for sources/rationale.
  RESERVED_HANDLES_FILE = Rails.root.join("config", "reserved_handles.txt")
  RESERVED_HANDLES = begin
    from_file = File.exist?(RESERVED_HANDLES_FILE) ? File.readlines(RESERVED_HANDLES_FILE, chomp: true) : []
    (CORE_RESERVED_HANDLES + from_file)
      .map { |line| line.to_s.strip.downcase }
      .reject { |line| line.empty? || line.start_with?("#") }
      .to_set
      .freeze
  end

  PRIVACY_KEYS = %w[is_public show_followers allow_follow allow_messages].freeze
  DEFAULT_PRIVACY = {
    "is_public" => true,
    "show_followers" => true,
    "allow_follow" => true,
    "allow_messages" => false
  }.freeze

  # Creator-page features, switched on per creator first and then for everyone
  # (CREATOR_PAGES.md §7). CREATOR_FEATURES=posts switches one on for all.
  FEATURES = %w[posts members].freeze

  belongs_to :user
  has_many :posts, dependent: :destroy
  has_many :follows, dependent: :delete_all, inverse_of: :profile
  has_many :collections, -> { order(:position, :id) }, dependent: :destroy, inverse_of: :profile
  # Phase 3: the tiers this creator offers, and their members.
  has_many :membership_tiers, -> { order(:position, :id) }, dependent: :destroy, inverse_of: :profile
  has_many :memberships, dependent: :destroy
  has_many :profile_links, -> { order(position: :asc) }, dependent: :destroy
  has_many :links, through: :profile_links
  # thin.ly Support: what this profile offers supporters, if anything.
  has_one :support_page, dependent: :destroy
  has_many :shop_listings, dependent: :destroy
  has_many :shop_orders, through: :shop_listings
  after_update :refresh_shop_destinations, if: :saved_change_to_handle?
  # The wide photo across the top of the page, with the profile photo on it.
  # One of the creator's own photos that isn't in a post (ProfilesController#update_cover).
  belongs_to :cover_media_asset, class_name: "MediaAsset", optional: true

  before_validation :normalize_handle

  validates :handle,
    presence: true,
    format: { with: HANDLE_FORMAT, message: "may only contain lowercase letters, numbers, dots, dashes and underscores" },
    length: { in: 2..30 },
    uniqueness: { case_sensitive: false }
  validate :handle_not_reserved
  validates :bio, length: { maximum: 160 }, allow_nil: true
  # accent is either a preset name or a custom hex color (#rrggbb) from the wheel.
  ACCENT_HEX_FORMAT = /\A#[0-9a-fA-F]{6}\z/
  validate :accent_preset_or_hex
  validate :cover_is_own_loose_photo, if: :cover_media_asset_id_changed?
  # Hidden words (phase 4): comments with them wait for the owner's review.
  before_validation :tidy_hidden_words, if: :will_save_change_to_hidden_words?
  validate :hidden_words_fit, if: :will_save_change_to_hidden_words?

  def accent_preset_or_hex
    return if ACCENTS.include?(accent) || accent.to_s.match?(ACCENT_HEX_FORMAT)
    errors.add(:accent, "must be a preset or a #RRGGBB hex color")
  end

  # The cover as the page shows it, or nil: only a photo that's ready and
  # public (a held or removed one never shows to anybody).
  def cover_photo_json
    asset = cover_media_asset
    return nil unless asset&.ready? && !asset.private?

    src = MediaAsset::WIDTHS.reverse_each.lazy.filter_map { |width| asset.url("w#{width}") }.first
    return nil unless src

    {
      src: src, srcset: asset.srcset.presence, width: asset.width, height: asset.height,
      placeholder: asset.placeholder, color: asset.dominant_color,
      focal_x: asset.focal_x, focal_y: asset.focal_y
    }
  end

  # For the page's owner only: which photo is the cover (to move it), and
  # whether visitors see it yet.
  def cover_owner_json
    asset = cover_media_asset
    status =
      if asset.nil? then nil
      elsif asset.ready? then "ready"
      elsif asset.held? then "held"
      elsif asset.status == "failed" then "removed"
      else "processing"
      end
    { cover_media_id: asset&.id, cover_photo_status: status }
  end

  scope :public_profiles, -> { where("privacy ->> 'is_public' = 'true'") }

  def self.find_by_handle(value)
    where("lower(handle) = ?", value.to_s.downcase.delete_prefix("@")).first
  end

  # Derive a valid, unique, non-reserved handle from a base string (e.g. an
  # email local-part). Appends a numeric suffix until it clears the reserved
  # list and the uniqueness check. Single source of truth for handle minting.
  def self.generate_unique_handle(base)
    candidate = base.to_s.downcase.gsub(/[^a-z0-9_.-]/, "")
    candidate = "user#{candidate}" if candidate.length < 2
    candidate = candidate[0, 28]

    handle = candidate
    suffix = 1
    while RESERVED_HANDLES.include?(handle) || where("lower(handle) = ?", handle).exists?
      handle = "#{candidate}#{suffix}"
      suffix += 1
    end
    handle
  end

  def to_param
    handle
  end

  def self.features_for_everyone
    ENV["CREATOR_FEATURES"].to_s.split(",").map { |name| name.strip.downcase } & FEATURES
  end

  def feature?(name)
    name = name.to_s
    Array(features).include?(name) || self.class.features_for_everyone.include?(name)
  end

  def posts_enabled? = feature?(:posts)
  def members_enabled? = feature?(:members)

  def enable_feature!(name)
    name = name.to_s
    raise ArgumentError, "Unknown feature: #{name}" unless FEATURES.include?(name)

    update!(features: (Array(features) | [ name ]))
  end

  def disable_feature!(name)
    update!(features: Array(features) - [ name.to_s ])
  end

  def published?
    published_at.present?
  end

  # Whether to show the blue "verified" badge: a paid-plan perk (X-style), or a
  # platform-set override on the `verified` column. Remembered on the record;
  # VerifiedBadges.preload answers it for a whole list of pages at once.
  def verified_badge?
    return @verified_badge unless @verified_badge.nil?

    @verified_badge = verified? || user.verified_member?
  end

  attr_writer :verified_badge

  def reload(*)
    @verified_badge = nil
    super
  end

  # Public URL of the profile — points at the SPA host that renders /@handle.
  def public_url
    base =
      if Rails.env.production?
        "https://thin.ly"
      else
        ENV["PROFILE_HOST"].presence || "http://localhost:4000"
      end
    "#{base}/@#{handle}"
  end

  # Privacy accessors (privacy is a jsonb blob with string keys).
  PRIVACY_KEYS.each do |flag|
    define_method("#{flag}?") { ActiveModel::Type::Boolean.new.cast(privacy&.dig(flag)) }
  end

  # The links a visitor may see: curated, visible, and currently active per the
  # governance state on the underlying Link. Pinned first, then by position.
  def public_profile_links
    profile_links
      .includes(:link)
      .select { |pl| pl.visible? && pl.link&.state == "active" }
      .sort_by { |pl| [ pl.pinned? ? 0 : 1, pl.position ] }
  end

  private

  def refresh_shop_destinations
    shop_listings.each do |item|
      item.channel_links.update_all(original_url: item.product_url, updated_at: Time.current)
    end
  end

  def normalize_handle
    self.handle = handle.to_s.strip.downcase.delete_prefix("@").presence
  end

  def tidy_hidden_words
    self.hidden_words = HiddenWords.tidy(hidden_words)
  end

  def hidden_words_fit
    if hidden_words.size > HiddenWords::LIMIT
      errors.add(:base, "You can hide up to #{HiddenWords::LIMIT} words and phrases.")
    elsif (long = hidden_words.find { |word| word.length > HiddenWords::LENGTH })
      errors.add(:base, "“#{long.truncate(24)}” is too long: each word or phrase can be up to #{HiddenWords::LENGTH} characters.")
    end
  end

  def handle_not_reserved
    return if handle.blank?
    errors.add(:handle, "is reserved") if RESERVED_HANDLES.include?(handle)
  end

  # Someone else's photo, or one of a post's, can never become this page's cover.
  def cover_is_own_loose_photo
    asset = cover_media_asset
    return if asset.nil?

    errors.add(:base, "That photo isn't yours.") if asset.user_id != user_id
    errors.add(:base, "That photo is in a post. Upload it again for your cover.") if asset.post_id.present?
    errors.add(:base, "That photo is for members only.") if asset.private?
  end
end
