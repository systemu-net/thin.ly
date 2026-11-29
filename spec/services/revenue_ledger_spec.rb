require "rails_helper"

RSpec.describe RevenueLedger do
  let(:user) { create(:user) }
  let(:subscription) { user.thinly_subscription }

  def item(amount:, interval: "month", count: nil, quantity: nil)
    recurring = { interval: interval, interval_count: count }.compact
    price = Stripe::Price.construct_from(id: "price_x", unit_amount: amount, recurring: recurring)
    Stripe::SubscriptionItem.construct_from({ price: price.to_hash, quantity: quantity }.compact)
  end

  describe ".stripe_item_monthly_cents" do
    it "reads a monthly price as it is" do
      expect(described_class.stripe_item_monthly_cents(item(amount: 2_900))).to eq(2_900)
    end

    it "spreads a yearly price over twelve months" do
      expect(described_class.stripe_item_monthly_cents(item(amount: 9_000, interval: "year"))).to eq(750)
    end

    it "multiplies by quantity and divides by the interval count" do
      expect(described_class.stripe_item_monthly_cents(item(amount: 900, quantity: 3))).to eq(2_700)
      expect(described_class.stripe_item_monthly_cents(item(amount: 9_000, count: 3))).to eq(3_000)
    end

    it "says nothing when Stripe sent no amount" do
      bare = double("item", price: double("price", id: "price_x"), plan: double("plan", interval: "month"))
      expect(described_class.stripe_item_monthly_cents(bare)).to be_nil
    end
  end

  describe ".apply!" do
    it "records a first payment as new revenue and stamps when paying started" do
      at = Time.zone.parse("2026-11-20 10:00")
      event = described_class.apply!(subscription, mrr_cents: 2_900, status: "active", at: at)

      expect(event).to have_attributes(name: "mrr.new", mrr_delta_cents: 2_900, mrr_after_cents: 2_900, user: user)
      expect(subscription.reload).to have_attributes(mrr_cents: 2_900, paying_since: at, canceled_at: nil)
    end

    it "writes nothing when the amount did not change" do
      described_class.apply!(subscription, mrr_cents: 900, status: "active")
      expect { described_class.apply!(subscription, mrr_cents: 900, status: "active") }.not_to change(AccountEvent, :count)
    end

    it "tells an upgrade from a downgrade" do
      described_class.apply!(subscription, mrr_cents: 900, status: "active")
      up = described_class.apply!(subscription, mrr_cents: 2_900, status: "active")
      down = described_class.apply!(subscription, mrr_cents: 750, status: "active")

      expect(up).to have_attributes(name: "mrr.expansion", mrr_delta_cents: 2_000)
      expect(down).to have_attributes(name: "mrr.contraction", mrr_delta_cents: -2_150)
    end

    it "keeps a past-due subscription as revenue until Stripe gives up on it" do
      described_class.apply!(subscription, mrr_cents: 2_900, status: "active")
      expect { described_class.apply!(subscription, mrr_cents: 2_900, status: "past_due") }.not_to change(AccountEvent, :count)
      expect(subscription.reload.mrr_cents).to eq(2_900)
    end

    it "does not count a trial as revenue" do
      expect(described_class.apply!(subscription, mrr_cents: 2_900, status: "trialing")).to be_nil
      expect(subscription.reload.mrr_cents).to eq(0)
    end

    it "calls a cancellation the customer's choice" do
      described_class.apply!(subscription, mrr_cents: 2_900, status: "active")
      churn = described_class.apply!(subscription, mrr_cents: 0, status: "canceled", previous_status: "active",
                                                   properties: { cancellation_reason: "cancellation_requested" })

      expect(churn).to have_attributes(name: "mrr.churn", mrr_delta_cents: -2_900, mrr_after_cents: 0)
      expect(churn.properties).to include("cause" => "canceled")
      expect(subscription.reload.canceled_at).to be_present
    end

    it "calls a churn after a failing card a failed payment" do
      described_class.apply!(subscription, mrr_cents: 2_900, status: "active")
      by_status = described_class.apply!(subscription, mrr_cents: 0, status: "canceled", previous_status: "past_due")
      expect(by_status.properties).to include("cause" => "failed_payment")

      described_class.apply!(subscription, mrr_cents: 900, status: "active")
      by_reason = described_class.apply!(subscription, mrr_cents: 0, status: "canceled", previous_status: "active",
                                                       properties: { cancellation_reason: "payment_failed" })
      expect(by_reason.properties).to include("cause" => "failed_payment")
    end

    it "calls a returning customer a reactivation, not new revenue" do
      described_class.apply!(subscription, mrr_cents: 900, status: "active")
      described_class.apply!(subscription, mrr_cents: 0, status: "canceled")
      back = described_class.apply!(subscription, mrr_cents: 900, status: "active")

      expect(back.name).to eq("mrr.reactivation")
      expect(subscription.reload.canceled_at).to be_nil
    end

    it "ignores LevelCode Cloud subscriptions" do
      levelcode = user.subscriptions.create!(product: "levelcode", customer_id: "cus_x")
      expect(described_class.apply!(levelcode, mrr_cents: 1_000, status: "active")).to be_nil
    end
  end

  describe ".backfill!" do
    it "records what already-paying customers pay, once, and marks it as backfilled" do
      subscription.update_columns(status: "active", interval: "year", current_period_start: 3.months.ago)
      subscription.plan.update!(name: "Creator")

      events = described_class.backfill!
      expect(events.map(&:name)).to eq([ "mrr.new" ])
      # The list price: $84 a year since 2026-11-28 (FROM_STRIPE=1 reads what each customer really pays).
      expect(events.first.mrr_after_cents).to eq(700)
      expect(events.first.properties).to include("backfilled" => true, "source" => "list_price")
      expect(described_class.backfill!).to be_empty
    end

    it "prefers an amount read from Stripe" do
      subscription.update_columns(status: "active", interval: "month")
      subscription.plan.update!(name: "Business")

      event = described_class.backfill!(amounts: { subscription.id => 4_500 }).first
      expect(event).to have_attributes(mrr_after_cents: 4_500)
      expect(event.properties).to include("source" => "stripe")
    end
  end
end
