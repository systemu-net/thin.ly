# == Schema Information
#
# Table name: support_pages
#
#  id                        :bigint           not null, primary key
#  allow_custom_amount       :boolean          default(TRUE), not null
#  currency                  :string           default("USD"), not null
#  enabled                   :boolean          default(FALSE), not null
#  goal_amount_cents         :bigint
#  goal_started_at           :datetime
#  goal_title                :string
#  headline                  :string
#  show_supporters           :boolean          default(TRUE), not null
#  suggested_quantities      :jsonb            not null
#  support_message           :text
#  thank_you_message         :text
#  unit_emoji                :string           default("☕"), not null
#  unit_name                 :string           default("coffee"), not null
#  unit_price_cents          :integer          default(500), not null
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  profile_id                :bigint           not null
#  stripe_monthly_product_id :string
#
# Indexes
#
#  index_support_pages_on_profile_id  (profile_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#

# What a creator offers on their @handle page: support sold in units they name
# ("coffee", "pizza", "film roll") at a price they set, with an optional goal.
class SupportPage < ApplicationRecord
  UNIT_PRICE_RANGE = (100..50_000)
  MAX_SUGGESTIONS = 4
  QUANTITY_RANGE = (1..100)

  belongs_to :profile
  has_many :supports, dependent: :delete_all

  delegate :user, to: :profile

  before_validation :normalize
  before_save :restart_goal, if: -> { will_save_change_to_goal_title? || will_save_change_to_goal_amount_cents? }

  validates :profile_id, uniqueness: true
  validates :unit_name, presence: true, length: { maximum: 20 }
  validates :unit_emoji, length: { maximum: 8 }
  validates :unit_price_cents, numericality: { only_integer: true, in: UNIT_PRICE_RANGE }
  validates :currency, inclusion: { in: LinkCampaign::CURRENCIES }
  validates :headline, length: { maximum: 80 }
  validates :support_message, length: { maximum: 240 }
  validates :thank_you_message, length: { maximum: 500 }
  validates :goal_title, length: { maximum: 80 }
  validates :goal_amount_cents, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 100_000_000 }, allow_nil: true
  validate :suggested_quantities_are_sane
  validate :currency_is_settled, if: -> { persisted? && will_save_change_to_currency? }

  def goal?
    goal_amount_cents.to_i.positive?
  end

  # Support paid since the current goal was set.
  def goal_raised_cents
    return 0 unless goal?

    scope = supports.paid
    scope = scope.where(paid_at: goal_started_at..) if goal_started_at
    scope.sum(:amount_cents)
  end

  private

  def normalize
    self.unit_name = unit_name.to_s.squish.presence
    self.unit_emoji = unit_emoji.to_s.strip
    self.currency = currency.to_s.upcase
    self.headline = headline.to_s.squish.presence
    self.support_message = support_message.to_s.strip.presence
    self.thank_you_message = thank_you_message.to_s.strip.presence
    self.goal_title = goal_title.to_s.squish.presence
    self.goal_amount_cents = nil if goal_amount_cents.to_i.zero?
    self.suggested_quantities = Array(suggested_quantities).map { |q| Integer(q, exception: false) }
  end

  def restart_goal
    self.goal_started_at = goal? ? Time.current : nil
  end

  def suggested_quantities_are_sane
    list = Array(suggested_quantities)
    if list.empty? || list.size > MAX_SUGGESTIONS
      errors.add(:suggested_quantities, "must offer between 1 and #{MAX_SUGGESTIONS} choices")
    elsif list.any? { |q| !q.is_a?(Integer) || !QUANTITY_RANGE.cover?(q) }
      errors.add(:suggested_quantities, "must be whole numbers from #{QUANTITY_RANGE.min} to #{QUANTITY_RANGE.max}")
    elsif list.uniq.size != list.size
      errors.add(:suggested_quantities, "must not repeat")
    end
  end

  # Earnings are reported as one total; a second currency would make that
  # total meaningless.
  def currency_is_settled
    errors.add(:currency, "cannot change once you have received support") if supports.paid.exists?
  end
end
