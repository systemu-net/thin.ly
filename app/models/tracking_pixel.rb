# == Schema Information
#
# Table name: tracking_pixels
#
#  id           :bigint           not null, primary key
#  active       :boolean          default(TRUE), not null
#  consent_mode :string           default("skip_regulated"), not null
#  name         :string
#  provider     :string           not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  pixel_id     :string           not null
#  user_id      :bigint           not null
#
# Indexes
#
#  index_tracking_pixels_on_user_id                            (user_id)
#  index_tracking_pixels_on_user_id_and_provider_and_pixel_id  (user_id,provider,pixel_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#

# An ad-platform pixel a customer wants fired when someone clicks their links.
#
# Every provider has a strict id format. That is a correctness check (a typo
# silently builds no audience) and a security boundary: the id is written into
# the redirect page that loads the vendor's script, so nothing but the
# allow-listed characters may ever reach it.
class TrackingPixel < ApplicationRecord
  PROVIDERS = {
    "meta"       => { name: "Meta Pixel",           format: /\A\d{10,20}\z/,       example: "1234567890123456",  where: "Events Manager → Data sources → your pixel → Settings" },
    "google_ads" => { name: "Google Ads tag",       format: /\AAW-\d{6,14}\z/,     example: "AW-123456789",      where: "Google Ads → Tools → Data manager → Google tag" },
    "ga4"        => { name: "Google Analytics 4",   format: /\AG-[A-Z0-9]{6,14}\z/, example: "G-AB12CD34EF",      where: "Analytics → Admin → Data streams → Measurement ID" },
    "gtm"        => { name: "Google Tag Manager",   format: /\AGTM-[A-Z0-9]{5,10}\z/, example: "GTM-ABC1234",     where: "Tag Manager → your container ID" },
    "linkedin"   => { name: "LinkedIn Insight Tag", format: /\A\d{4,12}\z/,        example: "1234567",           where: "Campaign Manager → Analyze → Insight Tag → Partner ID" },
    "tiktok"     => { name: "TikTok Pixel",         format: /\A[A-Z0-9]{16,24}\z/, example: "C1A2B3C4D5E6F7G8H9I0", where: "TikTok Ads Manager → Tools → Events → Web Events" },
    "x"          => { name: "X Pixel",              format: /\A[a-z0-9]{4,12}\z/,  example: "o1abc",             where: "X Ads → Tools → Events manager → Pixel ID" },
    "pinterest"  => { name: "Pinterest Tag",        format: /\A\d{10,16}\z/,       example: "2612345678901",     where: "Pinterest Ads → Conversions → Tag ID" },
    "reddit"     => { name: "Reddit Pixel",         format: /\A(?:t2|a2)_[a-z0-9]{4,16}\z/, example: "t2_ab12cd34", where: "Reddit Ads → Events Manager → Pixel ID" },
    "snapchat"   => { name: "Snap Pixel",           format: /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/, example: "12345678-abcd-1234-abcd-1234567890ab", where: "Snap Ads Manager → Events Manager → Pixel ID" },
    "bing"       => { name: "Microsoft Ads UET",    format: /\A\d{6,12}\z/,        example: "12345678",          where: "Microsoft Advertising → Tools → UET tag → Tag ID" }
  }.freeze

  CONSENT_MODES = %w[skip_regulated ask always].freeze

  belongs_to :user
  has_many :pixel_attachments, dependent: :destroy

  before_validation :normalize

  validates :provider, inclusion: { in: PROVIDERS.keys }
  validates :pixel_id, presence: true, uniqueness: { scope: %i[user_id provider], message: "is already saved" }
  validates :consent_mode, inclusion: { in: CONSENT_MODES }
  validates :name, length: { maximum: 60 }
  validate :pixel_id_matches_provider

  scope :active, -> { where(active: true) }

  def provider_name = PROVIDERS.dig(provider, :name) || provider

  # May this pixel fire for a visitor from `country` (ISO-2, may be nil)?
  # Returns :fire, :ask or :skip.
  #
  # A visitor whose country is unknown (no CDN header) is treated as being in a
  # regulated region: when in doubt, do not track.
  def decision_for(country)
    return :fire if consent_mode == "always"

    code = country.to_s.strip.upcase
    regulated = code.blank? || CampaignCatalog::CONSENT_REGIONS.include?(code)
    return :fire unless regulated

    consent_mode == "ask" ? :ask : :skip
  end

  def self.catalog
    PROVIDERS.map { |key, p| { key: key, name: p[:name], example: p[:example], where: p[:where] } }
  end

  private

  def normalize
    self.provider = provider.to_s.strip.downcase
    self.pixel_id = pixel_id.to_s.strip
    self.pixel_id = pixel_id.upcase if %w[google_ads ga4 gtm tiktok].include?(provider)
    self.name = name.to_s.strip.presence
  end

  def pixel_id_matches_provider
    spec = PROVIDERS[provider] or return
    return if pixel_id.match?(spec[:format])

    errors.add(:pixel_id, "does not look like a #{spec[:name]} id (expected something like #{spec[:example]})")
  end
end
