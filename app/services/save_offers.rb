# Cancelling, the thin.ly way: show what the customer would lose in their own
# numbers, ask why in one tap, offer the one thing that fits that reason — and
# always let them cancel on the very next click.
#
#   options(user)                 — what the flow shows (their numbers, reasons, offers per reason)
#   save!(user, offer:, ...)      — pause / 50% off two months / the cheaper plan
#   schedule_cancel!(user, ...)   — cancel at the end of the period they paid for
#   keep!(user)                   — undo a scheduled cancellation
#   resume!(user)                 — end a pause early
#
# Every outcome is written to the ledger, so the cockpit can show the save
# rate against the 15–30% a good cancellation flow keeps.
module SaveOffers
  REASONS = {
    "too_expensive" => "It costs too much",
    "not_using" => "I'm not using it enough",
    "seasonal" => "I only needed it for a while",
    "missing_feature" => "It's missing something I need",
    "switching" => "I'm moving to another tool",
    "not_working" => "Something isn't working",
    "other" => "Something else"
  }.freeze

  # Stripe's own cancellation feedback codes, so its dashboard agrees with ours.
  STRIPE_FEEDBACK = {
    "too_expensive" => "too_expensive", "not_using" => "unused", "seasonal" => "unused",
    "missing_feature" => "missing_features", "switching" => "switched_service",
    "not_working" => "low_quality", "other" => "other"
  }.freeze

  # The order offers are shown in, per reason. Only eligible ones are shown.
  OFFER_ORDER = {
    "too_expensive" => %w[discount downgrade pause],
    "not_using" => %w[pause downgrade],
    "seasonal" => %w[pause],
    "missing_feature" => %w[pause],
    "switching" => %w[discount pause],
    "not_working" => %w[pause],
    "other" => %w[pause discount]
  }.freeze

  PAUSE_MONTHS = [ 1, 2, 3 ].freeze
  DISCOUNT_PERCENT = 50
  DISCOUNT_MONTHS = 2
  COUPON_ID = "thinly_stay_50_off_2_months".freeze
  # One discount and one pause per customer per year: generous to someone
  # about to leave, not a monthly discount for anyone who clicks "cancel".
  COOLDOWN = 365.days

  SAVED = "retention.cancel_saved".freeze
  UNDONE = "retention.cancel_undone".freeze
  SCHEDULED = "billing.cancel_scheduled".freeze

  class Unavailable < StandardError; end

  module_function

  def options(user, now: Time.current)
    subscription = cancellable!(user)
    plan = PlanEntitlements.tier(user)
    interval = subscription.interval.to_s == "year" ? "year" : "month"
    offers = available_offers(user, subscription, plan, interval, now: now)
    {
      plan: plan,
      plan_label: plan.capitalize,
      interval: interval,
      price_cents: PlanCatalog.price_cents(plan, interval),
      ends_on: ((date = subscription.current_period_end&.to_date) && date >= now.to_date ? date.iso8601 : nil),
      loss: loss_summary(user, now: now),
      perks: PlanEntitlements.paid_perks(user),
      reasons: REASONS.map { |key, label| { key: key, label: label } },
      offers: offers,
      offers_by_reason: OFFER_ORDER.transform_values { |order| order.select { |type| offers.key?(type.to_sym) } }
    }
  end

  def save!(user, offer:, reason: nil, comment: nil, months: nil, now: Time.current)
    subscription = cancellable!(user)
    plan = PlanEntitlements.tier(user)
    interval = subscription.interval.to_s == "year" ? "year" : "month"
    available = available_offers(user, subscription, plan, interval, now: now)
    raise Unavailable, "That offer isn't available on your plan right now." unless available.key?(offer.to_s.to_sym)

    message =
      case offer.to_s
      when "pause" then pause!(subscription, months: months.to_i.clamp(PAUSE_MONTHS.min, PAUSE_MONTHS.max), now: now)
      when "discount" then discount!(subscription)
      when "downgrade" then downgrade!(subscription, available[:downgrade])
      end

    record(user, SAVED, subscription, offer: offer.to_s, reason: known_reason(reason), comment: clean(comment), months: months)
    message
  end

  def schedule_cancel!(user, reason:, comment: nil)
    subscription = cancellable!(user)
    reason = known_reason(reason)
    Stripe::Subscription.update(
      subscription.subscription_id,
      cancel_at_period_end: true,
      cancellation_details: { feedback: STRIPE_FEEDBACK.fetch(reason, "other"), comment: clean(comment) }.compact
    )
    subscription.update_columns(cancel_at_period_end: true)
    record(user, SCHEDULED, subscription, reason: reason, comment: clean(comment))
    ends = subscription.current_period_end&.strftime("%B %-d")
    "Your plan ends#{ends ? " on #{ends}" : " at the end of this billing period"}. Your links, QR codes and page keep working on Free."
  end

  def keep!(user)
    subscription = user.thinly_subscription
    raise Unavailable, "Your plan isn't set to end." unless subscription&.subscription_id.present? && subscription.cancel_at_period_end

    Stripe::Subscription.update(subscription.subscription_id, cancel_at_period_end: false)
    subscription.update_columns(cancel_at_period_end: false)
    record(user, UNDONE, subscription)
    "You're staying on #{PlanEntitlements.tier(user).capitalize}. Nothing changes."
  end

  def resume!(user)
    subscription = user.thinly_subscription
    raise Unavailable, "Your plan isn't paused." unless subscription&.subscription_id.present? && subscription.paused_until

    Stripe::Subscription.update(subscription.subscription_id, pause_collection: "")
    subscription.update_columns(paused_until: nil)
    "Welcome back — your plan is running again."
  end

  # ── offers ─────────────────────────────────────────────────────────────────

  def available_offers(user, subscription, plan, interval, now:)
    offers = {}
    # A pause or a discount on a renewal that is failing would only hide the
    # failed card; fixing the card (or a cheaper plan) is the honest offer.
    healthy = !(subscription.past_due_since || subscription.status == "past_due")
    monthly = interval == "month"
    if healthy && monthly && !used_recently?(user, "pause", now)
      offers[:pause] = { months: PAUSE_MONTHS }
    end
    if healthy && monthly && !used_recently?(user, "discount", now)
      price = PlanCatalog.price_cents(plan, interval)
      offers[:discount] = {
        percent: DISCOUNT_PERCENT, months: DISCOUNT_MONTHS,
        saves_cents: (price * DISCOUNT_PERCENT / 100.0 * DISCOUNT_MONTHS).round
      }
    end
    cheaper = PlanCatalog::TIERS.take_while { |tier| tier != plan }.last
    if cheaper
      offers[:downgrade] = {
        plan: cheaper, plan_label: cheaper.capitalize, interval: interval,
        price_cents: PlanCatalog.price_cents(cheaper, interval),
        saves_cents: PlanCatalog.price_cents(plan, interval) - PlanCatalog.price_cents(cheaper, interval)
      }
    end
    offers
  end

  def used_recently?(user, offer, now)
    AccountEvent.named(SAVED).where(user: user, occurred_at: (now - COOLDOWN)..now)
                .where("account_events.properties ->> 'offer' = ?", offer).exists?
  end

  def pause!(subscription, months:, now:)
    resumes_at = now + months.months
    Stripe::Subscription.update(subscription.subscription_id, pause_collection: { behavior: "void", resumes_at: resumes_at.to_i })
    subscription.update_columns(paused_until: resumes_at)
    "Paused until #{resumes_at.strftime("%B %-d")}. No charges until then, and your links, QR codes and page keep working."
  end

  def discount!(subscription)
    ensure_coupon!
    Stripe::Subscription.update(subscription.subscription_id, discounts: [ { coupon: COUPON_ID } ])
    "Done — your next #{DISCOUNT_MONTHS} months are #{DISCOUNT_PERCENT}% off."
  end

  def downgrade!(subscription, offer)
    price = PlanSwitch.price_for(PlanCatalog.lookup_key(offer[:plan], offer[:interval]))
    raise Unavailable, "That plan isn't available right now. Write to support@thin.ly and we'll sort it out." unless price

    PlanSwitch.call(subscription.subscription_id, price)
    "You're on #{offer[:plan_label]} now. The unused part of your old plan is credited to your next invoice."
  end

  def ensure_coupon!
    Stripe::Coupon.retrieve(COUPON_ID)
  rescue Stripe::InvalidRequestError
    Stripe::Coupon.create(
      id: COUPON_ID, percent_off: DISCOUNT_PERCENT, duration: "repeating", duration_in_months: DISCOUNT_MONTHS,
      name: "Stay with thin.ly: #{DISCOUNT_PERCENT}% off #{DISCOUNT_MONTHS} months"
    )
  end

  # ── what they would lose, in their own numbers ─────────────────────────────

  def loss_summary(user, now:)
    link_ids = user.links.select(:id)
    support = Support.paid.where(user_id: user.id)
    {
      links: user.links.count,
      clicks_last_30_days: Click.where(link_id: link_ids, is_bot: [ false, nil ], created_at: (now - 30.days)..now).count,
      qr_codes: user.qr_codes.count,
      supporters: support.count,
      earned_last_30_days_cents: support.where(paid_at: (now - 30.days)..now).sum(:amount_cents).to_i,
      campaigns_running: user.link_campaigns.where(default: false, state: "active").where.not(launched_at: nil).count
    }
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  def cancellable!(user)
    subscription = user.thinly_subscription
    unless subscription&.subscription_id.present? && RevenueLedger.paying?(subscription.status)
      raise Unavailable, "There's no paid plan to change on this account."
    end

    subscription
  end

  def record(user, name, subscription, **properties)
    AccountEvent.record!(user: user, name: name, mrr_after_cents: subscription.mrr_cents,
                         properties: properties.merge(plan: subscription.plan&.name).compact)
  end

  def known_reason(reason)
    REASONS.key?(reason.to_s) ? reason.to_s : "other"
  end

  def clean(text)
    text.to_s.gsub(/[[:cntrl:]&&[^\n]]/, " ").strip.first(500).presence
  end
end
