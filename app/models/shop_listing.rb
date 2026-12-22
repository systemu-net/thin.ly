# == Schema Information
#
# Table name: shop_listings
#
#  id            :bigint           not null, primary key
#  amount_cents  :integer          not null
#  cover_key     :string
#  currency      :string           not null
#  delivery_days :integer
#  description   :text             not null
#  file_key      :string
#  filename      :string
#  kind          :string           not null
#  lock_version  :integer          default(0), not null
#  published     :boolean          default(FALSE), not null
#  title         :string           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  profile_id    :bigint           not null
#
# Indexes
#
#  index_shop_listings_on_profile_id  (profile_id)
#
# Foreign Keys
#
#  fk_rails_...  (profile_id => profiles.id)
#
class ShopListing < ApplicationRecord
  LIMIT = 40
  PRODUCT_CHANNEL = "Product link".freeze
  belongs_to :profile
  # Deleting a creator account deletes its sales, as it does its tips and memberships.
  # The payments themselves stay in the creator's Stripe account.
  has_many :shop_orders, dependent: :destroy
  has_many :channel_links, -> { order(:id) }, class_name: "Link", dependent: :destroy, inverse_of: :shop_listing
  has_one :product_link, -> { where(shop_channel: PRODUCT_CHANNEL) }, class_name: "Link"

  scope :listed, -> { where(published: true).order(created_at: :desc, id: :desc) }

  normalizes :title, with: ->(text) { text.squish }
  normalizes :description, with: ->(text) { text.strip }
  validates :kind, inclusion: { in: %w[download commission] }
  validates :title, presence: true, length: { maximum: 90 }
  validates :description, presence: true, length: { maximum: 1500 }
  validates :currency, inclusion: { in: LinkCampaign::CURRENCIES }
  validates :amount_cents, numericality: { only_integer: true, in: Support::MIN_AMOUNT_CENTS..Support::MAX_AMOUNT_CENTS }
  validates :delivery_days, numericality: { only_integer: true, in: 1..180 }, if: :commission?
  validates :file_key, presence: { message: "is missing. Upload the product file first." }, unless: :commission?
  validate :own_cover
  after_create :ensure_product_link!
  after_update :sync_link_titles, if: :saved_change_to_title?
  after_update_commit :discard_unused_revision, if: :saved_change_to_file_key?
  after_destroy_commit :discard_file

  def commission? = kind == "commission"

  def product_url = "#{profile.public_url}?item=#{id}#shop"

  def ensure_product_link!
    self.product_link = create_channel!(PRODUCT_CHANNEL) unless product_link
    product_link
  end

  def create_channel!(name)
    channel_links.create!(user: profile.user, use_default_domain: false, original_url: product_url,
                          shop_channel: name, title: link_title(name))
  end

  def self.ready?(profile)
    SupportPayments.enabled? && MediaStorage.configured? && profile.is_public? && !profile.user.fan? && profile.user.creator_account&.ready?
  end

  def self.storefront(profile)
    return [] unless ready?(profile)

    profile.shop_listings.listed.includes(:product_link).map(&:card)
  end

  # Private files and internal storage paths never travel with a listing.
  def card
    { id: id, kind: kind, title: title, description: description, amount_cents: amount_cents, currency: currency,
      delivery_days: delivery_days, cover_url: cover_url, version: lock_version,
      short_url: published? && product_link&.shop_live? ? product_link.thinly_url : nil }
  end

  private

  def link_title(name)
    name == PRODUCT_CHANNEL ? "Shop: #{title}" : "#{name}: #{title}"
  end

  def sync_link_titles
    channel_links.each { |link| link.update!(title: link_title(link.shop_channel)) }
  end

  def discard_unused_revision
    ShopFile.discard(file_key_before_last_save)
  rescue StandardError => e
    Rails.logger.warn("[Shop listing #{id}] unused revision not removed: #{e.class}")
  end

  def discard_file
    ShopFile.discard(file_key)
  rescue StandardError => e
    Rails.logger.warn("[Shop listing #{id}] file not removed: #{e.class}")
  end

  def own_cover
    errors.add(:cover_key, "is invalid") if cover_key.present? && !S3Uploads.own_key?(cover_key, profile.user_id)
  end

  def cover_url
    return if cover_key.blank?
    return "/#{cover_key}" if S3Uploads.local?

    S3Uploads.resource.bucket(S3Uploads.bucket).object(cover_key).public_url.to_s
  end
end
