# Failed-payment recovery: a card that fails should not quietly turn into a
# lost customer.
#
#   failed!     — a renewal failed: note when it started and what is owed, record
#                 it once, and say whether this is the first failure (so the
#                 webhook sends the first notice exactly once, not on every retry)
#   recovered!  — a payment went through after failing: record the monthly
#                 revenue that was kept, clear the state
#   stopped!    — the subscription ended while failing (the ledger records that churn)
#   send_due_reminders! — daily: the day-3 reminder and the day-7 last notice
#   sync_card!  — the customer saved a new card: put it on the subscription too
#                 and retry the open invoice right away
#
# Stripe keeps retrying on its own schedule (Smart Retries); this makes sure the
# customer knows, can fix it in one step, and that the cockpit can count what
# was saved.
module PaymentRecovery
  # Notice number => days after the first failure it goes out (the first
  # notice is sent by the webhook as it happens).
  REMINDERS = { 2 => 3, 3 => 7 }.freeze
  SAVED_EVENT = "retention.payment_recovered".freeze
  FAILED_EVENT = "billing.payment_failed".freeze

  module_function

  def failed!(subscription, invoice, at: Time.current)
    return false unless subscription && subscription.product == RevenueLedger::PRODUCT

    first = subscription.past_due_since.nil?
    next_attempt = read(invoice, :next_payment_attempt)
    dunning = (first ? {} : subscription.dunning.to_h).merge(
      "invoice_id" => read(invoice, :id),
      "invoice_url" => read(invoice, :hosted_invoice_url),
      "amount_cents" => read(invoice, :amount_due) || read(invoice, :amount_remaining) || fallback_amount(subscription),
      "currency" => read(invoice, :currency).to_s.upcase.presence || "USD",
      "attempts" => read(invoice, :attempt_count),
      "next_attempt_at" => next_attempt ? Time.at(next_attempt).utc.iso8601 : nil
    ).compact
    dunning.merge!("notices_sent" => 1, "last_notice_at" => at.utc.iso8601) if first

    subscription.update_columns(past_due_since: subscription.past_due_since || at, dunning: dunning)
    if first
      AccountEvent.record!(
        user: subscription.user, name: FAILED_EVENT, mrr_after_cents: subscription.mrr_cents, at: at,
        properties: { amount_cents: dunning["amount_cents"], attempts: dunning["attempts"], plan: subscription.plan&.name }
      )
    end
    first
  end

  # The money kept is what the customer goes on paying each month.
  def recovered!(subscription, at: Time.current, via: nil)
    return false unless subscription&.past_due_since

    kept = subscription.mrr_cents.to_i.positive? ? subscription.mrr_cents : fallback_monthly(subscription)
    AccountEvent.record!(
      user: subscription.user, name: SAVED_EVENT, mrr_after_cents: kept, at: at,
      properties: {
        days_failing: ((at - subscription.past_due_since) / 1.day).round(1),
        notices_sent: subscription.dunning.to_h["notices_sent"].to_i,
        amount_cents: subscription.dunning.to_h["amount_cents"],
        via: via
      }.compact
    )
    subscription.update_columns(past_due_since: nil, dunning: {})
    true
  end

  def stopped!(subscription)
    return unless subscription&.past_due_since

    subscription.update_columns(past_due_since: nil, dunning: {})
  end

  def due_reminders(now: Time.current)
    Subscription.where(product: RevenueLedger::PRODUCT, status: "past_due").where.not(past_due_since: nil)
                .includes(:user, :plans).filter_map do |subscription|
      number = subscription.dunning.to_h["notices_sent"].to_i + 1
      days = REMINDERS[number]
      next unless days && subscription.past_due_since <= now - days.days

      [ subscription, number ]
    end
  end

  def send_due_reminders!(now: Time.current)
    due_reminders(now: now).map do |subscription, number|
      email = number == REMINDERS.keys.max ? :final_notice : :reminder
      PaymentRecoveryMailer.with(subscription: subscription).public_send(email).deliver_later
      subscription.update_columns(dunning: subscription.dunning.merge("notices_sent" => number, "last_notice_at" => now.utc.iso8601))
      [ subscription.id, email ]
    end
  end

  # The customer saved a new default card (in the billing portal). A subscription
  # bought through Checkout keeps its own card, which Stripe would go on
  # retrying, so the new card is put on the subscription and the open invoice is
  # paid with it now. Returns :paid, :declined or nil (nothing to do).
  def sync_card!(subscription, payment_method)
    return nil unless subscription&.past_due_since && payment_method.present? && subscription.subscription_id.present?
    return nil if subscription.dunning.to_h["synced_payment_method"] == payment_method

    Stripe::Subscription.update(subscription.subscription_id, default_payment_method: payment_method)
    subscription.update_columns(dunning: subscription.dunning.merge("synced_payment_method" => payment_method))
    invoice_id = subscription.dunning.to_h["invoice_id"]
    return :synced if invoice_id.blank?

    Stripe::Invoice.pay(invoice_id, payment_method: payment_method)
    :paid
  rescue Stripe::CardError => e
    Rails.logger.info("[PaymentRecovery] retry with the new card was declined for subscription #{subscription.id}: #{e.message}")
    :declined
  end

  # A customer-facing view of where things stand, for the billing page and banner.
  def summary(subscription)
    return nil unless subscription&.past_due_since

    dunning = subscription.dunning.to_h
    {
      since: subscription.past_due_since.iso8601,
      amount_cents: dunning["amount_cents"],
      currency: dunning["currency"] || "USD",
      invoice_url: dunning["invoice_url"],
      next_attempt_at: dunning["next_attempt_at"],
      attempts: dunning["attempts"]
    }
  end

  def fallback_amount(subscription)
    PlanCatalog.price_cents(subscription.plan&.name, subscription.interval).nonzero?
  end

  def fallback_monthly(subscription)
    PlanCatalog.monthly_cents(subscription.plan&.name, subscription.interval)
  end

  def read(object, attribute)
    RevenueLedger.read(object, attribute)
  end
end
