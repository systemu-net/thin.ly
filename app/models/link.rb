# == Schema Information
#
# Table name: links
#
#  id                   :bigint           not null, primary key
#  activates_at         :datetime
#  click_cap            :integer
#  clicks_count         :integer          default(0), not null
#  description          :text
#  expired_redirect_url :string
#  expires_at           :datetime
#  governance_enabled   :boolean          default(FALSE), not null
#  is_safe              :boolean
#  last_scanned_at      :datetime
#  lookup_code          :string
#  original_url         :string
#  password_digest      :string
#  password_protected   :boolean          default(FALSE), not null
#  paused_redirect_url  :string
#  scan_failures        :integer          default(0)
#  shop_channel         :string
#  state                :string           default("active"), not null
#  title                :string
#  variant              :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  campaign_channel_id  :bigint
#  custom_domain_id     :bigint
#  link_campaign_id     :bigint
#  shop_listing_id      :bigint
#  user_id              :bigint           not null
#
# Indexes
#
#  index_links_on_activates_at                 (activates_at)
#  index_links_on_campaign_channel_id          (campaign_channel_id)
#  index_links_on_custom_domain_id             (custom_domain_id)
#  index_links_on_expires_at                   (expires_at)
#  index_links_on_is_safe                      (is_safe)
#  index_links_on_is_safe_and_last_scanned_at  (is_safe,last_scanned_at)
#  index_links_on_last_scanned_at              (last_scanned_at)
#  index_links_on_link_campaign_id             (link_campaign_id)
#  index_links_on_state                        (state)
#  index_links_on_user_and_clicks_count        (user_id,clicks_count)
#  index_links_on_user_and_created             (user_id,created_at)
#  index_links_on_user_id                      (user_id)
#  unique_shop_channel                         (shop_listing_id, lower((shop_channel)::text)) UNIQUE WHERE (shop_listing_id IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (campaign_channel_id => campaign_channels.id) ON DELETE => nullify
#  fk_rails_...  (custom_domain_id => custom_domains.id) ON DELETE => nullify
#  fk_rails_...  (link_campaign_id => link_campaigns.id)
#  fk_rails_...  (shop_listing_id => shop_listings.id)
#  fk_rails_...  (user_id => users.id)
#
class Link < ApplicationRecord
  include LinkGovernance

  belongs_to :user
  belongs_to :shop_listing, optional: true, inverse_of: :channel_links
  has_many :qr_codes, -> { order(created_at: :desc) }, dependent: :destroy
  has_many :clicks, dependent: :destroy
  has_many :api_requests, as: :logable, dependent: :destroy
  has_many :resources, as: :linkable, dependent: :destroy
  has_many :brand_pages, through: :resources, source: :page
  has_many :threat_detections, as: :detectable, dependent: :destroy

  # Same gap as on User: these four have a foreign key to links with no
  # association here, so destroying a link — including via `user.destroy`, which
  # cascades through has_many :links — hit a PG::ForeignKeyViolation.
  #
  # All four are `link_id NOT NULL`, so :destroy is the only option; none of them
  # means anything without its link. (link_governance_logs is :nullify from User
  # but :destroy from here — the log survives losing its actor, not its link.)
  has_many :link_destination_histories, dependent: :destroy
  has_many :link_routing_rules, dependent: :destroy
  has_many :link_governance_logs, dependent: :destroy
  has_many :profile_links, dependent: :destroy

  # Campaign attribution. A link may sit in one channel of a guided campaign
  # ("Reddit Ads"); conversions and pixels hang off the link itself so they
  # survive the link being moved between campaigns.
  belongs_to :campaign_channel, optional: true
  has_many :conversions, dependent: :delete_all

  # The customer's own domain this link is shown with (go.yourbrand.com/abc);
  # nil is thin.ly. A link resolves on thin.ly and on all of its owner's
  # domains, so changing this never breaks a link already shared.
  belongs_to :custom_domain, optional: true
  # New links take the owner's default live domain unless told not to (the
  # customer picked thin.ly, or named another domain).
  attribute :use_default_domain, :boolean, default: true
  has_many :pixel_attachments, as: :attachable, dependent: :destroy
  has_many :tracking_pixels, through: :pixel_attachments


  validates_presence_of :original_url, :lookup_code
  validates_uniqueness_of :lookup_code
  validate :original_url_format
  # The campaign id reaches the API as a plain parameter. Without this check any
  # account could file a link under someone else's campaign — and so into their
  # report, behind their pause switch and in front of their pixels. A new link
  # never gets this far with a campaign that is not its owner's (see
  # assign_default_campaign); this is what refuses a move.
  validate :campaign_belongs_to_owner, if: :will_save_change_to_link_campaign_id?
  validate :domain_belongs_to_owner, if: :will_save_change_to_custom_domain_id?
  validates :shop_channel, presence: true, length: { maximum: 48 }, uniqueness: { scope: :shop_listing_id, case_sensitive: false }, if: :shop_listing_id?
  validate :fixed_product_destination, if: :shop_listing_id?

  after_create :update_lookup_code
  before_validation :assign_default_campaign, on: :create
  before_validation :assign_default_domain, on: :create
  before_validation :set_lookup_code, on: :create
  before_validation :leave_channel_of_other_campaign

  # The address people are given: the customer's own domain while it is live,
  # thin.ly otherwise (a broken domain falls back, so nothing shown is dead).
  def shortened_url
    domain = custom_domain
    return domain.url_for(lookup_code) if domain&.live?

    thinly_url
  end

  # thin.ly's address for this link — it always works, whatever the domain.
  def thinly_url = "#{(ENV['DEV_HOST'].presence || 'https://thin.ly').chomp('/')}/#{lookup_code}"

  def shop_live?
    active? && !expired_or_over_cap? && is_safe != false && (!activates_at || activates_at <= Time.current)
  end

  def shop_details
    { code: lookup_code, name: shop_channel, short_url: thinly_url, active: shop_live? }
  end

  # Host of the destination URL, e.g. "youtube.com" — shown under link rows on
  # the public profile. nil for malformed URLs.
  def host
    URI.parse(original_url.to_s).host
  rescue URI::InvalidURIError
    nil
  end

  def has_qr_code?(user)
    qr_codes.where(user_id: user.id).any?
  end

  # Pixels that should fire when this link is clicked: its own, plus those of
  # the campaign it belongs to. One query; empty for the vast majority of links.
  def firing_pixels
    scope = PixelAttachment.where(attachable_type: "Link", attachable_id: id)
    if link_campaign_id
      scope = scope.or(PixelAttachment.where(attachable_type: "LinkCampaign", attachable_id: link_campaign_id))
    end
    # Scoped to the link's owner as well, so a link can only ever fire pixels
    # that belong to the account it belongs to.
    TrackingPixel.active.where(user_id: user_id, id: scope.select(:tracking_pixel_id)).order(:id).to_a
  end

  # Should a click on this link be given a click id for conversion tracking?
  #
  # Shop channels track their product. Other links in a guided campaign follow
  # that campaign's switch. And
  # any link that points at a thin.ly @handle page gets one while Support is on,
  # so the money a supporter pays there can be credited to the link they came
  # through — a plain short link in a bio included.
  def tracks_conversions?
    return SupportPayments.enabled? if shop_listing_id?

    if link_campaign_id.present? && (campaign = link_campaign)&.guided?
      return campaign.track_conversions?
    end

    SupportPayments.enabled? && SupportPayments.profile_url?(original_url)
  end

  scope :safe_links, -> { where(is_safe: true) }
  scope :unsafe_links, -> { where(is_safe: false) }
  scope :unscanned_links, -> { where(is_safe: nil) }

  # Sorting scopes
  scope :by_created_asc, -> { order(created_at: :asc) }
  scope :by_created_desc, -> { order(created_at: :desc) }
  scope :by_clicks_asc, -> { order(clicks_count: :asc) }
  scope :by_clicks_desc, -> { order(clicks_count: :desc) }
  scope :by_last_clicked_asc, -> {
    left_joins(:clicks)
      .group(:id)
      .order(Arel.sql("MAX(clicks.created_at) ASC NULLS FIRST"))
  }
  scope :by_last_clicked_desc, -> {
    left_joins(:clicks)
      .group(:id)
      .order(Arel.sql("MAX(clicks.created_at) DESC NULLS LAST"))
  }

  private

  def fixed_product_destination
    if new_record?
      errors.add(:shop_listing, "must belong to the link owner") unless shop_listing&.profile&.user_id == user_id
    elsif will_save_change_to_original_url? || will_save_change_to_shop_channel? || will_save_change_to_user_id?
      errors.add(:base, "Shop links stay attached to their product and channel.")
    end
  end

  def original_url_format
    uri = URI.parse(original_url)
    errors.add(:original_url, "Invalid URL format") if uri.host.nil?
  rescue URI::InvalidURIError => e
    Rails.logger.error(e.message)
  end

  # A new link goes to the campaign it was given when that campaign is its
  # owner's, and to the owner's Default campaign otherwise. "Otherwise" covers no
  # campaign, an id that no longer exists (a campaign deleted since the client
  # last looked) and another account's campaign alike — the response carries
  # link_campaign_id, so a client can always see where the link landed.
  def assign_default_campaign
    return if user.blank? || own_campaign?

    self.link_campaign = user.link_campaigns.find_by(default: true)
  end

  def own_campaign?
    link_campaign.present? && link_campaign.user_id == user_id
  end

  def assign_default_domain
    return if custom_domain_id.present? || !use_default_domain || user.blank?

    domain = user.custom_domains.live.find_by(default: true)
    self.custom_domain = domain if domain && PlanEntitlements.limit(user, :custom_domains).positive?
  end

  # Same answer for an unknown id and another account's, as for campaigns.
  def domain_belongs_to_owner
    return if custom_domain_id.blank? || custom_domain&.user_id == user_id

    errors.add(:custom_domain, "was not found on this account")
  end

  # An unknown id and another account's id get the same answer, so the error
  # says nothing about which campaign ids exist.
  def campaign_belongs_to_owner
    return if link_campaign_id.blank? || own_campaign?

    errors.add(:link_campaign, "was not found on this account")
  end

  # A channel belongs to exactly one campaign. A link that moves to another
  # campaign (or out of campaigns) leaves the channel too, so it can never count
  # toward a channel of a campaign it is no longer part of.
  def leave_channel_of_other_campaign
    return if campaign_channel_id.blank?
    return unless will_save_change_to_link_campaign_id? || will_save_change_to_campaign_channel_id?

    self.campaign_channel = nil if campaign_channel&.link_campaign_id != link_campaign_id
  end

  def set_lookup_code
    self.lookup_code = SecureRandom.uuid if lookup_code.blank?
  end

  def update_lookup_code
    self.update_column(:lookup_code, sqids_service.generate(id, user_id))
  end

  def decode(lookup_code)
    sqids_service.decode(lookup_code)
  end

  def find_by_lookup_code(lookup_code)
    link_id = decode(lookup_code).first
    Rails.logger.info("Decoded link_id: #{link_id}")
    Link.find_by(id: link_id)
  end

  def sqids_service
    @sqids_service ||= SqidsService.instance
  end
end
