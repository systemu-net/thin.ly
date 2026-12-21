require "rails_helper"

RSpec.describe SaveOffers do
  # A period that has not ended yet is what makes `ends_on` appear. Relative to now, so the examples do not
  # depend on the calendar (a fixed date here started failing the day it passed).
  let(:period_end) { 10.days.from_now.change(hour: 12) }

  def customer(plan:, interval: "month")
    paying_customer(plan: plan, interval: interval).tap do |user|
      user.thinly_subscription.update_columns(current_period_end: period_end)
    end
  end

  before do
    allow(Stripe::Subscription).to receive(:update)
  end

  describe ".options" do
    it "shows the customer's own numbers and the offers that fit each reason" do
      user = customer(plan: "business")
      clicks_for(user, count: 42, days: 10)
      clicks_for(user, count: 9, days: 3, bot: true)

      options = described_class.options(user)
      expect(options).to include(plan: "business", interval: "month", price_cents: 9_900, ends_on: period_end.to_date.iso8601)
      expect(options[:loss]).to include(links: 2, clicks_last_30_days: 42) # bot clicks left out
      expect(options[:offers].keys).to contain_exactly(:pause, :discount, :downgrade)
      expect(options[:offers][:downgrade]).to include(plan: "influencer", price_cents: 2_900, saves_cents: 7_000)
      expect(options[:offers][:discount]).to include(percent: 50, months: 2, saves_cents: 9_900)
      expect(options[:offers_by_reason]["too_expensive"]).to eq(%w[discount downgrade pause])
      expect(options[:offers_by_reason]["seasonal"]).to eq(%w[pause])
    end

    it "has no cheaper plan to offer someone on Creator" do
      expect(described_class.options(customer(plan: "creator"))[:offers].keys).to contain_exactly(:pause, :discount)
    end

    it "offers a yearly customer only the cheaper yearly plan (no pause or discount on a year paid up front)" do
      options = described_class.options(customer(plan: "influencer", interval: "year"))
      expect(options[:offers].keys).to eq([ :downgrade ])
      expect(options[:offers][:downgrade]).to include(plan: "creator", interval: "year", price_cents: 8_400)
    end

    it "offers a customer whose card is failing only the cheaper plan, not a pause or a discount" do
      user = customer(plan: "business")
      user.thinly_subscription.update_columns(status: "past_due", past_due_since: 2.days.ago)
      expect(described_class.options(user)[:offers].keys).to eq([ :downgrade ])
    end

    it "leaves out an end date that has already passed" do
      user = customer(plan: "creator")
      user.thinly_subscription.update_columns(current_period_end: 3.days.ago)
      expect(described_class.options(user)[:ends_on]).to be_nil
    end

    it "refuses an account with no paid plan" do
      expect { described_class.options(create(:user)) }.to raise_error(SaveOffers::Unavailable)
    end
  end

  describe ".save!" do
    it "pauses billing instead of cancelling, and records the save" do
      user = customer(plan: "influencer")
      travel_to(Time.zone.parse("2026-11-26 12:00")) do
        message = described_class.save!(user, offer: "pause", months: 2, reason: "seasonal", comment: "Back in spring")

        expect(message).to eq("Paused until January 26. No charges until then, and your links, QR codes and page keep working.")
        expect(Stripe::Subscription).to have_received(:update).with(
          user.thinly_subscription.subscription_id,
          pause_collection: { behavior: "void", resumes_at: Time.zone.parse("2027-01-26 12:00").to_i }
        )
      end
      expect(user.thinly_subscription.reload.paused_until).to eq(Time.zone.parse("2027-01-26 12:00"))
      saved = AccountEvent.named("retention.cancel_saved").find_by!(user: user)
      expect(saved.mrr_after_cents).to eq(2_900)
      expect(saved.properties).to include("offer" => "pause", "reason" => "seasonal", "comment" => "Back in spring", "months" => "2").or include("months" => 2)
    end

    it "gives 50% off the next two months, creating the coupon the first time" do
      user = customer(plan: "creator")
      allow(Stripe::Coupon).to receive(:retrieve).and_raise(Stripe::InvalidRequestError.new("No such coupon", "id"))
      allow(Stripe::Coupon).to receive(:create)

      expect(described_class.save!(user, offer: "discount", reason: "too_expensive")).to eq("Done — your next 2 months are 50% off.")
      expect(Stripe::Coupon).to have_received(:create).with(hash_including(id: SaveOffers::COUPON_ID, percent_off: 50, duration: "repeating", duration_in_months: 2))
      expect(Stripe::Subscription).to have_received(:update).with(user.thinly_subscription.subscription_id, discounts: [ { coupon: SaveOffers::COUPON_ID } ])
    end

    it "does not offer the same discount twice in a year" do
      user = customer(plan: "creator")
      allow(Stripe::Coupon).to receive(:retrieve)
      described_class.save!(user, offer: "discount", reason: "too_expensive")

      expect(described_class.options(user)[:offers].keys).to eq([ :pause ])
      expect { described_class.save!(user, offer: "discount") }.to raise_error(SaveOffers::Unavailable, /isn't available/)
    end

    it "moves to the cheaper plan with the unused part credited" do
      user = customer(plan: "business")
      price = double("price", id: "price_influencer", unit_amount: 2_900)
      allow(PlanSwitch).to receive(:price_for).with("influencer").and_return(price)
      allow(PlanSwitch).to receive(:call).and_return(:downgraded)

      message = described_class.save!(user, offer: "downgrade", reason: "too_expensive")
      expect(message).to eq("You're on Influencer now. The unused part of your old plan is credited to your next invoice.")
      expect(PlanSwitch).to have_received(:call).with(user.thinly_subscription.subscription_id, price)
    end
  end

  describe "cancelling and changing your mind" do
    it "cancels at the end of the period with the reason passed to Stripe, then keeps the plan on request" do
      user = customer(plan: "creator")
      subscription_id = user.thinly_subscription.subscription_id

      message = described_class.schedule_cancel!(user, reason: "switching", comment: "Trying another tool")
      expect(message).to eq("Your plan ends on #{period_end.strftime("%B %-d")}. Your links, QR codes and page keep working on Free.")
      expect(Stripe::Subscription).to have_received(:update).with(
        subscription_id, cancel_at_period_end: true,
                         cancellation_details: { feedback: "switched_service", comment: "Trying another tool" }
      )
      expect(user.thinly_subscription.reload.cancel_at_period_end).to be(true)

      expect(described_class.keep!(user)).to eq("You're staying on Creator. Nothing changes.")
      expect(Stripe::Subscription).to have_received(:update).with(subscription_id, cancel_at_period_end: false)
      expect(AccountEvent.where(user: user).pluck(:name)).to include("billing.cancel_scheduled", "retention.cancel_undone")
    end

    it "ends a pause early" do
      user = customer(plan: "creator")
      user.thinly_subscription.update_columns(paused_until: 20.days.from_now)

      expect(described_class.resume!(user)).to eq("Welcome back — your plan is running again.")
      expect(Stripe::Subscription).to have_received(:update).with(user.thinly_subscription.subscription_id, pause_collection: "")
      expect(user.thinly_subscription.reload.paused_until).to be_nil
    end
  end
end
