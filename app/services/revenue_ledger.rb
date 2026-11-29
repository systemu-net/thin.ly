# Turns a change in what a thin.ly subscription is worth into a line in the
# ledger (AccountEvent), and keeps the subscription's own revenue columns current.
#
#   RevenueLedger.apply!(subscription, mrr_cents: 2_900, status: "active", previous_status: nil)
#   # => writes "mrr.new" +$29.00 the first time, "mrr.expansion" when it grows, ...
#
# Only the link product ("linkly") is counted. LevelCode Cloud subscriptions
# share the table but are a different business with their own reports.
#
# Nothing here talks to Stripe. The webhook reads Stripe's numbers and passes
# them in; when Stripe did not send an amount, the caller falls back to the list
# price in PlanCatalog.
module RevenueLedger
  PRODUCT = "linkly".freeze

  # A past-due subscription is still revenue until Stripe gives up on it. It is
  # shown as "at risk" in the cockpit, not removed.
  PAYING_STATUSES = %w[active past_due].freeze
  FAILED_PAYMENT_STATUSES = %w[past_due unpaid incomplete incomplete_expired].freeze

  module_function

  def paying?(status)
    PAYING_STATUSES.include?(status.to_s)
  end

  # The monthly equivalent of a Stripe subscription item, in cents: a $90/year
  # price is 750, a quantity of 3 is three times the price. nil when Stripe did
  # not say what the price is.
  def stripe_item_monthly_cents(item)
    price = read(item, :price)
    plan = read(item, :plan)
    amount = read(price, :unit_amount)
    amount = read(plan, :amount) if amount.nil?
    return nil if amount.nil?

    recurring = read(price, :recurring)
    interval = read(recurring, :interval) || read(plan, :interval)
    count = [ (read(recurring, :interval_count) || read(plan, :interval_count) || 1).to_i, 1 ].max
    quantity = [ (read(item, :quantity) || 1).to_i, 1 ].max

    per_month =
      case interval.to_s
      when "year" then amount / 12.0
      when "week" then amount * 52 / 12.0
      when "day" then amount * 365 / 12.0
      else amount.to_f
      end
    (per_month * quantity / count).round
  end

  # The subscription now pays `mrr_cents` a month while in `status`. Writes the
  # movement (nothing when the amount did not change) and returns the event.
  #
  # `properties[:cancellation_reason]` is Stripe's cancellation_details.reason
  # ("cancellation_requested", "payment_failed", "payment_disputed"); it decides
  # whether a churn was the customer's choice or a card that never got fixed.
  # `paused: true` (billing paused instead of cancelled) records the drop to
  # zero as a pause rather than a churn; the later return is a resume.
  def apply!(subscription, mrr_cents:, status:, previous_status: nil, at: Time.current, properties: {}, paused: false)
    return unless subscription && subscription.product == PRODUCT

    before = subscription.mrr_cents.to_i
    after = paying?(status) && !paused ? mrr_cents.to_i.clamp(0, 100_000_000) : 0
    return if before == after

    name = paused && after.zero? ? AccountEvent::MRR_PAUSED : event_name(subscription, before, after)
    props = properties.merge(status: status.to_s.presence, previous_status: previous_status.to_s.presence)
    if name == AccountEvent::MRR_CHURN
      props[:cause] = churn_cause(previous_status, status, properties[:cancellation_reason])
    end

    Subscription.transaction do
      columns = { mrr_cents: after, canceled_at: name == AccountEvent::MRR_CHURN ? at : nil }
      columns[:paying_since] = at if before.zero? && name != AccountEvent::MRR_RESUMED
      subscription.update_columns(columns)
      AccountEvent.record!(
        user: subscription.user,
        name: name,
        mrr_delta_cents: after - before,
        mrr_after_cents: after,
        properties: props,
        at: at
      )
    end
  end

  # Gives subscriptions that were paying before the ledger existed their current
  # value, so the cockpit's MRR is right from day one. Their lines are marked
  # `backfilled`, and the cockpit leaves them out of "new this month".
  #
  # `amounts` maps a subscription id to cents (from Stripe, when the caller asked
  # for it); anything missing falls back to the list price.
  def backfill!(amounts: {}, at: Time.current)
    scope = Subscription.where(product: PRODUCT, status: PAYING_STATUSES, mrr_cents: 0)
    scope.includes(:plans, :user).find_each.filter_map do |subscription|
      cents = amounts[subscription.id] || PlanCatalog.monthly_cents(subscription.plan&.name, subscription.interval)
      next if cents.to_i.zero?

      apply!(
        subscription,
        mrr_cents: cents,
        status: subscription.status,
        at: subscription.current_period_start || at,
        properties: {
          backfilled: true,
          source: amounts.key?(subscription.id) ? "stripe" : "list_price",
          plan: subscription.plan&.name,
          interval: subscription.interval
        }
      )
    end
  end

  def event_name(subscription, before, after)
    return AccountEvent::MRR_CHURN if after.zero?
    return (after > before ? AccountEvent::MRR_EXPANSION : AccountEvent::MRR_CONTRACTION) if before.positive?

    last = AccountEvent.mrr.where(user_id: subscription.user_id).order(:occurred_at, :id).last
    return AccountEvent::MRR_RESUMED if last&.name == AccountEvent::MRR_PAUSED

    returning = subscription.paying_since.present? ||
                AccountEvent.where(user_id: subscription.user_id, name: AccountEvent::MRR_CHURN).exists?
    returning ? AccountEvent::MRR_REACTIVATION : AccountEvent::MRR_NEW
  end

  def churn_cause(previous_status, status, reason)
    case reason.to_s
    when "payment_failed" then return "failed_payment"
    when "payment_disputed" then return "dispute"
    when "cancellation_requested" then return "canceled"
    end
    return "failed_payment" if FAILED_PAYMENT_STATUSES.include?(previous_status.to_s)
    return "failed_payment" if %w[unpaid incomplete_expired].include?(status.to_s)

    "canceled"
  end

  # Reads an attribute from a Stripe object without assuming it is there: older
  # API versions, replayed events and test doubles do not all carry every field.
  def read(object, attribute)
    return nil if object.nil?
    return object[attribute] || object[attribute.to_s] if object.is_a?(Hash)

    object.respond_to?(attribute) ? object.public_send(attribute) : nil
  rescue StandardError
    nil
  end
end
