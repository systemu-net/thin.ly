# What a customer sees about their own plan: what they pay, when it renews or
# ends, and whether a payment is failing (with the open invoice to pay). Feeds
# the billing page and the app-wide "your payment didn't go through" banner.
module BillingStatus
  module_function

  def for(user)
    subscription = user.thinly_subscription
    tier = PlanEntitlements.tier(user)
    interval = subscription&.interval.presence
    {
      plan: tier,
      plan_label: tier.capitalize,
      interval: tier == "free" ? nil : interval,
      status: status_of(subscription, tier),
      price_cents: price_cents(subscription, tier, interval),
      renews_on: renews_on(subscription, tier),
      ends_on: subscription&.cancel_at_period_end ? subscription.current_period_end&.to_date&.iso8601 : nil,
      paused_until: paused?(subscription) ? subscription.paused_until.to_date.iso8601 : nil,
      past_due: PaymentRecovery.summary(subscription) || legacy_past_due(subscription),
      perks: PlanEntitlements.paid_perks(user),
      annual_offer: AnnualSwitch.offer(user),
      can_manage: user.stripe_id.present?
    }
  end

  def status_of(subscription, tier)
    return "free" if tier == "free" || subscription.nil?
    return "past_due" if subscription.past_due_since || subscription.status == "past_due"
    return "canceling" if subscription.cancel_at_period_end
    return "paused" if paused?(subscription)

    subscription.status.presence || "active"
  end

  def paused?(subscription)
    subscription&.paused_until.present? && subscription.paused_until.future?
  end

  def price_cents(subscription, tier, interval)
    return 0 if tier == "free"

    list = PlanCatalog.price_cents(tier, interval)
    return list if list.positive?
    return 0 unless subscription&.mrr_cents.to_i.positive?

    interval == "year" ? subscription.mrr_cents * 12 : subscription.mrr_cents
  end

  # Only a date still ahead, on a plan that is paid up: while a renewal is
  # failing, "renews" would promise something that has not happened.
  def renews_on(subscription, tier)
    return nil if tier == "free" || subscription.nil? || subscription.cancel_at_period_end
    return nil if subscription.past_due_since || subscription.status == "past_due" || paused?(subscription)

    date = subscription.current_period_end&.to_date
    date && date >= Date.current ? date.iso8601 : nil
  end

  # Past due before recovery tracking existed: no invoice details, but the
  # customer still needs to know.
  def legacy_past_due(subscription)
    return nil unless subscription&.status == "past_due"

    { since: nil, amount_cents: nil, currency: "USD", invoice_url: nil, next_attempt_at: nil, attempts: nil }
  end
end
