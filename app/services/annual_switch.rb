# Monthly → yearly: two months free for the customer, a year of commitment and
# the cash up front for thin.ly. Offered on the billing page to monthly payers
# in good standing.
module AnnualSwitch
  EVENT = "retention.switched_to_annual".freeze

  module_function

  # What the billing page shows, or nil when it doesn't apply.
  def offer(user)
    subscription = user.thinly_subscription
    plan = PlanEntitlements.tier(user)
    return nil unless eligible?(subscription, plan)

    {
      plan: plan,
      year_cents: PlanCatalog.price_cents(plan, "year"),
      month_cents: PlanCatalog.price_cents(plan, "month"),
      savings_cents: PlanCatalog.annual_savings_cents(plan)
    }
  end

  def call(user)
    subscription = user.thinly_subscription
    plan = PlanEntitlements.tier(user)
    raise SaveOffers::Unavailable, "Yearly billing isn't available on this plan right now." unless eligible?(subscription, plan)

    price = PlanSwitch.price_for(PlanCatalog.lookup_key(plan, "year"))
    raise SaveOffers::Unavailable, "Yearly billing isn't set up yet. Write to support@thin.ly and we'll switch you by hand." unless price

    PlanSwitch.call(subscription.subscription_id, price)
    subscription.update_columns(interval: "year")
    AccountEvent.record!(user: user, name: EVENT, mrr_after_cents: PlanCatalog.monthly_cents(plan, "year"),
                         properties: { plan: plan, savings_cents: PlanCatalog.annual_savings_cents(plan) })
    "You're on yearly billing now: #{PlanFit.money(PlanCatalog.price_cents(plan, "year"))} a year, two months free. " \
      "What's left of this month is credited against it."
  end

  def eligible?(subscription, plan)
    return false unless subscription&.subscription_id.present? && PlanCatalog.known?(plan)
    return false unless subscription.status == "active" && subscription.interval.to_s == "month"
    return false if subscription.cancel_at_period_end || subscription.past_due_since
    return false if subscription.paused_until&.future?

    true
  end
end
