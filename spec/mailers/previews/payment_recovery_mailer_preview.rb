# Preview the failed-payment notes at /rails/mailers/payment_recovery_mailer
#
# Fills in a failing payment on a paying customer's subscription in memory only
# (nothing is saved), so previewing never changes data.
class PaymentRecoveryMailerPreview < ActionMailer::Preview
  def first_notice
    PaymentRecoveryMailer.with(subscription: sample).first_notice
  end

  def reminder
    PaymentRecoveryMailer.with(subscription: sample).reminder
  end

  def final_notice
    PaymentRecoveryMailer.with(subscription: sample).final_notice
  end

  private

  def sample
    user = User.joins(:subscriptions).where(subscriptions: { product: "linkly" }).where.not(subscriptions: { mrr_cents: 0 }).first || User.first
    subscription = user.thinly_subscription
    subscription.past_due_since = 3.days.ago
    subscription.dunning = {
      "amount_cents" => 2_900, "currency" => "USD", "next_attempt_at" => 4.days.from_now.utc.iso8601,
      "invoice_url" => "https://invoice.stripe.com/i/acct_preview/test_preview", "notices_sent" => 1
    }
    subscription
  end
end
