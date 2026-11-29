require "rails_helper"

RSpec.describe PaymentRecovery do
  let(:user) { paying_customer(plan: "influencer", interval: "month") }
  let(:subscription) { user.thinly_subscription }

  def invoice(**overrides)
    Stripe::Invoice.construct_from({
      id: "in_fail_1", customer: "cus_x", amount_due: 2_900, currency: "usd", attempt_count: 1,
      next_payment_attempt: Time.zone.parse("2026-11-29 15:00").to_i,
      hosted_invoice_url: "https://invoice.stripe.com/i/acct_1/test_abc"
    }.merge(overrides))
  end

  before { ActionMailer::Base.deliveries.clear }

  describe ".failed!" do
    it "starts recovery once: notes what is owed and when Stripe tries again, and records the failure" do
      at = Time.zone.parse("2026-11-26 10:00")
      expect(described_class.failed!(subscription, invoice, at: at)).to be(true)

      expect(subscription.reload.past_due_since).to eq(at)
      expect(subscription.dunning).to include(
        "invoice_id" => "in_fail_1", "amount_cents" => 2_900, "currency" => "USD", "attempts" => 1,
        "next_attempt_at" => "2026-11-29T15:00:00Z", "notices_sent" => 1,
        "invoice_url" => "https://invoice.stripe.com/i/acct_1/test_abc"
      )
      expect(AccountEvent.named("billing.payment_failed").where(user: user).count).to eq(1)
    end

    it "treats Stripe's later retries as the same failure" do
      described_class.failed!(subscription, invoice, at: 3.days.ago)
      again = described_class.failed!(subscription, invoice(attempt_count: 2, next_payment_attempt: 4.days.from_now.to_i))

      expect(again).to be(false)
      expect(subscription.reload.past_due_since).to be_within(1.second).of(3.days.ago)
      expect(subscription.dunning).to include("attempts" => 2, "notices_sent" => 1)
      expect(AccountEvent.named("billing.payment_failed").count).to eq(1)
    end
  end

  describe ".recovered!" do
    it "records the monthly revenue kept and clears the failure" do
      described_class.failed!(subscription, invoice, at: 4.days.ago)
      expect(described_class.recovered!(subscription, via: "invoice_paid")).to be(true)

      saved = AccountEvent.named("retention.payment_recovered").find_by!(user: user)
      expect(saved.mrr_after_cents).to eq(2_900)
      expect(saved.properties).to include("notices_sent" => 1, "via" => "invoice_paid")
      expect(saved.properties["days_failing"]).to be_within(0.1).of(4.0)
      expect(subscription.reload).to have_attributes(past_due_since: nil, dunning: {})
    end

    it "does nothing for a subscription that was not failing" do
      expect(described_class.recovered!(subscription)).to be(false)
      expect(AccountEvent.named("retention.payment_recovered")).to be_empty
    end
  end

  describe ".send_due_reminders!" do
    before do
      subscription.update_columns(status: "past_due")
      described_class.failed!(subscription, invoice, at: Time.current)
      ActionMailer::Base.deliveries.clear # the operators' new-signup note
    end

    it "sends the day-3 reminder, then the day-7 last notice, each once" do
      expect(described_class.send_due_reminders!(now: 2.days.from_now)).to be_empty

      expect(described_class.send_due_reminders!(now: 3.days.from_now + 1.hour)).to eq([ [ subscription.id, :reminder ] ])
      expect(described_class.send_due_reminders!(now: 4.days.from_now)).to be_empty

      expect(described_class.send_due_reminders!(now: 7.days.from_now + 1.hour)).to eq([ [ subscription.id, :final_notice ] ])
      expect(described_class.send_due_reminders!(now: 9.days.from_now)).to be_empty

      expect(ActionMailer::Base.deliveries.map(&:subject)).to eq([
        "Reminder: update your card to keep thin.ly Influencer",
        "Last try on November 29: keep your thin.ly Influencer plan"
      ])
    end

    it "stops once the card is fixed" do
      described_class.recovered!(subscription)
      subscription.update_columns(status: "active")
      expect(described_class.send_due_reminders!(now: 8.days.from_now)).to be_empty
    end
  end

  describe ".sync_card!" do
    before do
      subscription.update_columns(status: "past_due")
      described_class.failed!(subscription, invoice)
    end

    it "puts the new card on the subscription and pays the open invoice with it" do
      allow(Stripe::Subscription).to receive(:update)
      allow(Stripe::Invoice).to receive(:pay)

      expect(described_class.sync_card!(subscription, "pm_new")).to eq(:paid)
      expect(Stripe::Subscription).to have_received(:update).with(subscription.subscription_id, default_payment_method: "pm_new")
      expect(Stripe::Invoice).to have_received(:pay).with("in_fail_1", payment_method: "pm_new")
      expect(described_class.sync_card!(subscription, "pm_new")).to be_nil
    end

    it "reports a decline without raising" do
      allow(Stripe::Subscription).to receive(:update)
      allow(Stripe::Invoice).to receive(:pay).and_raise(Stripe::CardError.new("Your card was declined.", "card", code: "card_declined"))

      expect(described_class.sync_card!(subscription, "pm_other")).to eq(:declined)
    end

    it "leaves a healthy subscription alone" do
      described_class.recovered!(subscription)
      allow(Stripe::Subscription).to receive(:update)
      expect(described_class.sync_card!(subscription, "pm_new")).to be_nil
      expect(Stripe::Subscription).not_to have_received(:update)
    end
  end
end
