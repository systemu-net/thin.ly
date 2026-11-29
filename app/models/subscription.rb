# == Schema Information
#
# Table name: subscriptions
#
#  id                   :bigint           not null, primary key
#  cancel_at_period_end :boolean          default(FALSE), not null
#  canceled_at          :datetime
#  current_period_end   :datetime
#  current_period_start :datetime
#  dunning              :jsonb            not null
#  interval             :string
#  mrr_cents            :integer          default(0), not null
#  past_due_since       :datetime
#  paused_until         :datetime
#  paying_since         :datetime
#  product              :string           default("linkly"), not null
#  status               :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  customer_id          :string
#  stripe_price_id      :string
#  subscription_id      :string
#  user_id              :bigint           not null
#
# Indexes
#
#  index_subscriptions_on_past_due_since       (past_due_since)
#  index_subscriptions_on_product_and_status   (product,status)
#  index_subscriptions_on_user_id              (user_id)
#  index_subscriptions_on_user_id_and_product  (user_id,product)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class Subscription < ApplicationRecord
  belongs_to :user
  has_many :plans, dependent: :destroy

  # Product-scoped lookup (SPEC §6). Default product is the link-shortener.
  scope :for_product, ->(product) { where(product: product) }

  # thin.ly subscriptions that bring in money right now (a failing card still
  # counts until Stripe gives up on it — the cockpit shows it as at risk).
  scope :paying, -> { where(product: RevenueLedger::PRODUCT, status: RevenueLedger::PAYING_STATUSES).where("mrr_cents > 0") }

  def paying?
    product == RevenueLedger::PRODUCT && RevenueLedger.paying?(status) && mrr_cents.to_i.positive?
  end

  after_commit :create_default_plan, on: :create

  def plan
    @plan ||= plans.first
  end

  private

  def create_default_plan
    return if plans.any?

    plans.create(Plan::DEFAULT_PLAN)
  end
end
