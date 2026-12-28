# == Schema Information
#
# Table name: memberships
#
#  id                         :bigint           not null, primary key
#  amount_cents               :integer          not null
#  cancel_at_period_end       :boolean          default(FALSE), not null
#  creator_notified_at        :datetime
#  currency                   :string           not null
#  current_period_end         :datetime
#  ended_at                   :datetime
#  interval                   :string           not null
#  kind                       :string           default("tier"), not null
#  notify_posts               :boolean          default(TRUE), not null
#  platform_fee_bps           :integer          default(0), not null
#  referrer                   :string
#  started_at                 :datetime
#  status                     :string           default("incomplete"), not null
#  total_paid_cents           :integer          default(0), not null
#  utm                        :jsonb            not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  campaign_channel_id        :bigint
#  click_id                   :bigint
#  link_campaign_id           :bigint
#  link_id                    :bigint
#  member_user_id             :bigint           not null
#  post_id                    :bigint
#  profile_id                 :bigint           not null
#  stripe_checkout_session_id :string
#  stripe_customer_id         :string
#  stripe_subscription_id     :string
#  tier_id                    :bigint
#
# Indexes
#
#  index_memberships_on_member_user_id_and_status   (member_user_id,status)
#  index_memberships_on_post_id                     (post_id)
#  index_memberships_on_profile_id                  (profile_id)
#  index_memberships_on_profile_id_and_status       (profile_id,status)
#  index_memberships_on_stripe_checkout_session_id  (stripe_checkout_session_id) UNIQUE WHERE (stripe_checkout_session_id IS NOT NULL)
#  index_memberships_on_stripe_subscription_id      (stripe_subscription_id) UNIQUE WHERE (stripe_subscription_id IS NOT NULL)
#  index_memberships_on_tier_id                     (tier_id)
#
# Foreign Keys
#
#  fk_rails_...  (member_user_id => users.id) ON DELETE => cascade
#  fk_rails_...  (post_id => posts.id) ON DELETE => nullify
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#  fk_rails_...  (tier_id => membership_tiers.id) ON DELETE => nullify
#
class Membership < ApplicationRecord
  KINDS = %w[tier monthly].freeze
  STATUSES = %w[incomplete active past_due canceled].freeze
  # Stripe retries a failed renewal for a while; members keep access meanwhile.
  CURRENT = %w[active past_due].freeze
  CONVERSION_EVENT = "membership".freeze

  belongs_to :profile
  belongs_to :member, class_name: "User", foreign_key: :member_user_id, inverse_of: :memberships_held
  belongs_to :tier, class_name: "MembershipTier", optional: true, inverse_of: :memberships
  belongs_to :post, optional: true
  belongs_to :click, optional: true
  belongs_to :link, optional: true
  has_many :payments, class_name: "MembershipPayment", dependent: :destroy

  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
  validates :interval, inclusion: { in: MembershipTier::INTERVALS }

  scope :current, -> { where(status: CURRENT) }

  def current? = CURRENT.include?(status)
  def label = tier&.name || "Monthly supporter"
  def monthly_cents = interval == "year" ? (amount_cents / 12.0).round : amount_cents

  # Stripe's subscription statuses, as access sees them.
  def self.status_from(stripe_status)
    case stripe_status.to_s
    when "active", "trialing" then "active"
    when "past_due" then "past_due"
    when "incomplete" then "incomplete"
    else "canceled"
    end
  end

  # Does this membership open a members-only post? Its own tier always does;
  # otherwise anything worth as much a month as the tier the post asks for.
  def unlocks?(post) = current? && covers?(post)

  # Check a proposed purchase against the same floor before opening Checkout.
  def covers?(post)
    return false unless post.profile_id == profile_id
    return true if post.min_tier_id.nil? || post.min_tier_id == tier_id

    monthly_cents >= post.min_tier.monthly_cents
  end

  # The subscription as Stripe reports it (webhook or retrieved). Safe to run
  # any number of times with the same subscription.
  def apply_subscription!(subscription)
    became_current = false
    with_lock do
      # A canceled subscription ID cannot be reused. A later delivery of
      # an earlier snapshot must not reopen it or undo a paid checkout.
      return self if ended_at?

      was = status
      stripe_status = StripeFields.value(subscription, :status)
      return self if current? && stripe_status == "incomplete"

      self.stripe_subscription_id ||= subscription.id
      self.stripe_customer_id ||= StripeFields.value(subscription, :customer)
      self.status = self.class.status_from(stripe_status)
      self.cancel_at_period_end = StripeFields.value(subscription, :cancel_at_period_end) == true
      period_end = StripeFields.period_end(subscription)
      self.current_period_end = Time.zone.at(period_end) if period_end
      self.started_at ||= Time.current if current?
      # Paused and unpaid subscriptions also lose access, but can recover.
      self.ended_at = Time.current if %w[canceled incomplete_expired].include?(stripe_status)
      became_current = !CURRENT.include?(was) && current? && was == "incomplete"
      save!
    end
    welcome! if became_current
    self
  end

  # The first payment arrived (checkout completed, or the first invoice paid).
  def activate!(subscription_id: nil, customer_id: nil)
    became_current = false
    with_lock do
      self.stripe_subscription_id ||= subscription_id
      self.stripe_customer_id ||= customer_id
      if status == "incomplete"
        self.status = "active"
        self.started_at ||= Time.current
        became_current = true
      end
      save!
    end
    welcome! if became_current
    self
  end

  # One paid invoice. Recorded once whatever the number of deliveries.
  def record_payment!(invoice)
    now = Time.current
    paid_at = StripeFields.value(invoice, :status_transitions, :paid_at)
    MembershipPayment.upsert_all(
      [ {
        membership_id: id, stripe_invoice_id: invoice.id,
        amount_cents: StripeFields.value(invoice, :amount_paid).to_i,
        fee_cents: StripeFields.value(invoice, :application_fee_amount).to_i,
        currency: StripeFields.value(invoice, :currency).to_s.upcase.presence || currency,
        paid_at: paid_at ? Time.zone.at(paid_at) : now, created_at: now, updated_at: now
      } ],
      unique_by: :stripe_invoice_id,
      on_duplicate: Arel.sql(
        "membership_id = EXCLUDED.membership_id, amount_cents = EXCLUDED.amount_cents, fee_cents = EXCLUDED.fee_cents, " \
        "currency = EXCLUDED.currency, paid_at = COALESCE(membership_payments.paid_at, EXCLUDED.paid_at), updated_at = EXCLUDED.updated_at"
      )
    )
    recount!
  end

  # Runs after every paid invoice and every refund.
  def recount!
    update_columns(total_paid_cents: payments.sum("amount_cents - refunded_cents"), updated_at: Time.current)
    record_conversion
  end

  def conversion_external_id
    "membership-#{id}"
  end

  private

  # The member as a conversion on the click that brought them, which is what
  # puts membership money into link, channel and campaign reports, as
  # Support#record_conversion does for a support. A member is one supporter
  # however many months they pay, so it is one conversion: it appears with
  # the first payment, its value follows what they have actually paid
  # (renewals add, refunds take away), and it is withdrawn when all of it has
  # been refunded.
  def record_conversion
    return unless click

    if total_paid_cents <= 0
      membership_conversions.delete_all
      return
    end

    Conversion.record_for_click!(
      click,
      event_name: CONVERSION_EVENT, value_cents: total_paid_cents, currency: currency,
      external_id: conversion_external_id, source: "membership", occurred_at: first_paid_at
    )
    membership_conversions.where.not(value_cents: total_paid_cents).update_all(value_cents: total_paid_cents, updated_at: Time.current)
  rescue StandardError => e
    # Attribution must never undo a payment that Stripe has confirmed.
    Rails.logger.error("[Membership #{id}] conversion not recorded: #{e.class}: #{e.message}")
  end

  # Scoped to `source: "membership"`, which only this model writes, so no
  # customer-supplied conversion is ever changed or removed here.
  def membership_conversions
    Conversion.where(source: "membership", event_name: CONVERSION_EVENT, external_id: conversion_external_id)
  end

  def first_paid_at
    payments.where.not(paid_at: nil).minimum(:paid_at) || started_at || Time.current
  end

  # Once per membership: the member's welcome note, and the creator's notice.
  def welcome!
    claimed = self.class.where(id: id, creator_notified_at: nil).update_all(creator_notified_at: Time.current)
    return unless claimed == 1

    Notification.deliver!(recipient: profile.user, actor: member, kind: "member.joined", subject: self,
                          data: { "name" => member.profile&.display_name.presence || member.email.split("@").first,
                                  "label" => label, "kind" => kind, "amount_cents" => amount_cents, "currency" => currency,
                                  "interval" => interval })
    MembershipMailer.with(membership_id: id).welcome.deliver_later
    MembershipMailer.with(membership_id: id).new_member.deliver_later if SupportMailer.wanted_by?(profile.user)
  end
end
