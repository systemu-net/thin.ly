# == Schema Information
#
# Table name: membership_tiers
#
#  id                :bigint           not null, primary key
#  active            :boolean          default(TRUE), not null
#  benefits          :jsonb            not null
#  currency          :string           default("USD"), not null
#  interval          :string           default("month"), not null
#  name              :string           not null
#  position          :integer          default(0), not null
#  price_cents       :integer          not null
#  stripe_price_key  :string
#  welcome_note      :text
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  profile_id        :bigint           not null
#  stripe_price_id   :string
#  stripe_product_id :string
#
# Indexes
#
#  index_membership_tiers_on_profile_id_and_position  (profile_id,position)
#
# Foreign Keys
#
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#
class MembershipTier < ApplicationRecord
  INTERVALS = %w[month year].freeze
  NAME_LIMIT = 40
  MAX_BENEFITS = 8
  BENEFIT_LIMIT = 120
  WELCOME_LIMIT = 2_000
  MIN_PRICE_CENTS = 100
  MAX_PRICE_CENTS = 100_000

  belongs_to :profile
  has_many :memberships, foreign_key: :tier_id, inverse_of: :tier, dependent: :nullify
  has_many :posts, foreign_key: :min_tier_id, inverse_of: :min_tier, dependent: :nullify

  validates :name, presence: true, length: { maximum: NAME_LIMIT }
  validates :price_cents, numericality: { only_integer: true, greater_than_or_equal_to: MIN_PRICE_CENTS, less_than_or_equal_to: MAX_PRICE_CENTS }
  validates :interval, inclusion: { in: INTERVALS }
  validates :currency, format: { with: /\A[A-Z]{3}\z/ }
  validates :welcome_note, length: { maximum: WELCOME_LIMIT }
  validate :benefits_are_short_lines
  # A new tier, or bringing a retired one back, counts against the plan.
  validate :within_plan, if: -> { active? && (new_record? || will_save_change_to_active?) }

  before_validation { self.benefits = Array(benefits).map { |b| b.to_s.squish }.compact_blank.first(MAX_BENEFITS) }

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :id) }

  # What it costs a month, to compare tiers billed monthly and yearly.
  def monthly_cents = interval == "year" ? (price_cents / 12.0).round : price_cents

  # The Stripe price a member is charged must match these; a change means a
  # new price for new members (existing members keep theirs).
  def price_key = "#{price_cents}-#{currency.downcase}-#{interval}"

  def members_count = memberships.current.count

  private

  def benefits_are_short_lines
    errors.add(:benefits, "can each be up to #{BENEFIT_LIMIT} characters") if Array(benefits).any? { |b| b.length > BENEFIT_LIMIT }
  end

  # Free 1 · Creator 3 · Influencer 10 · Business unlimited (CREATOR_PAGES.md §16).
  def within_plan
    return unless profile

    limit = PlanEntitlements.limit(profile.user, :member_tiers)
    return if profile.membership_tiers.active.count < limit

    errors.add(:base, "Your #{PlanEntitlements.tier(profile.user).capitalize} plan includes #{limit} #{'tier'.pluralize(limit)}. Upgrade to add more.")
  end
end
