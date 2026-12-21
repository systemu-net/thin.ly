require "rails_helper"

# The Stripe webhook feeds the revenue ledger the sales cockpit reads: what a
# customer pays after every subscription change, and why they left.
RSpec.describe "Stripe webhooks feed the revenue ledger", type: :request do
  let(:user) { create(:user, stripe_id: "cus_revenue") }
  let(:subscription) { user.thinly_subscription }

  before do
    subscription.update_columns(subscription_id: "sub_revenue", status: "incomplete", interval: "month")
    metadata = { "name" => "Creator", "links" => "300", "qr_codes" => "300", "brand_pages" => "3", "campaigns" => "10" }
    allow(Stripe::Product).to receive(:retrieve).and_return(double("product", metadata: double(as_json: metadata), name: "Creator"))
    ActionMailer::Base.deliveries.clear
  end

  def stripe_subscription(status: "active", amount: 900, interval: "month", lookup_key: "creator", cancellation: nil)
    {
      id: "sub_revenue", object: "subscription", customer: "cus_revenue", status: status,
      cancel_at_period_end: false, cancellation_details: cancellation,
      items: {
        object: "list",
        data: [ {
          object: "subscription_item", quantity: 1,
          current_period_start: 1.day.ago.to_i, current_period_end: 29.days.from_now.to_i,
          plan: { object: "plan", product: "prod_creator", interval: interval, amount: amount, nickname: "Creator" },
          price: { object: "price", id: "price_#{lookup_key}", unit_amount: amount, lookup_key: lookup_key,
                   product: "prod_creator", nickname: "Creator", recurring: { interval: interval, interval_count: 1 } }
        } ]
      }
    }.compact
  end

  def deliver(type, object)
    event = Stripe::Event.construct_from(id: "evt_#{SecureRandom.hex(8)}", object: "event", type: type, data: { object: object })
    allow(Stripe::Webhook).to receive(:construct_event).and_return(event)
    # customer.subscription.updated is synced from Stripe's current state; here that is what was delivered.
    allow(Stripe::Subscription).to receive(:retrieve).and_return(event.data.object)
    post "/api/v1/webhooks", params: "{}",
                             headers: { "Content-Type" => "application/json", "Stripe-Signature" => "t=1,v1=sig" }
    expect(response).to have_http_status(:ok)
  end

  it "records the first payment, an upgrade and a cancellation, with the amounts Stripe charged" do
    deliver("customer.subscription.updated", stripe_subscription(amount: 900))
    deliver("customer.subscription.updated", stripe_subscription(amount: 29_000, interval: "year", lookup_key: "influencer_year"))
    deliver("customer.subscription.deleted",
            stripe_subscription(status: "canceled", amount: 29_000, interval: "year", lookup_key: "influencer_year",
                                cancellation: { reason: "cancellation_requested", feedback: "too_expensive", comment: "Busy season is over" }))

    events = AccountEvent.mrr.where(user: user).order(:id)
    expect(events.map(&:name)).to eq(%w[mrr.new mrr.expansion mrr.churn])
    expect(events.map(&:mrr_delta_cents)).to eq([ 900, 1_517, -2_417 ])
    expect(events.last.properties).to include("cause" => "canceled", "feedback" => "too_expensive",
                                              "comment" => "Busy season is over", "plan" => "Creator")
    expect(subscription.reload).to have_attributes(mrr_cents: 0, status: "canceled")
  end

  it "counts a subscription Stripe gave up on after failed payments as a failed payment, not a choice" do
    deliver("customer.subscription.updated", stripe_subscription(amount: 2_900))
    deliver("customer.subscription.updated", stripe_subscription(status: "past_due", amount: 2_900))
    expect(subscription.reload.mrr_cents).to eq(2_900)

    deliver("customer.subscription.deleted",
            stripe_subscription(status: "canceled", amount: 2_900, cancellation: { reason: "payment_failed" }))

    churn = AccountEvent.named("mrr.churn").find_by(user: user)
    expect(churn.properties).to include("cause" => "failed_payment", "previous_status" => "past_due")
  end

  it "records a pause as a pause, not a lost customer, and the return as a resume" do
    deliver("customer.subscription.updated", stripe_subscription(amount: 2_900))
    paused = stripe_subscription(amount: 2_900).merge(pause_collection: { behavior: "void", resumes_at: 40.days.from_now.to_i })
    deliver("customer.subscription.updated", paused)

    expect(subscription.reload).to have_attributes(mrr_cents: 0, canceled_at: nil)
    expect(subscription.paused_until).to be_within(1.second).of(Time.zone.at(paused[:pause_collection][:resumes_at]))

    deliver("customer.subscription.updated", stripe_subscription(amount: 2_900))
    expect(AccountEvent.mrr.where(user: user).order(:id).pluck(:name)).to eq(%w[mrr.new mrr.paused mrr.resumed])
    expect(subscription.reload).to have_attributes(mrr_cents: 2_900, paused_until: nil)
  end

  it "keeps the webhook working when the ledger cannot be written" do
    allow(RevenueLedger).to receive(:apply!).and_raise(ActiveRecord::StatementInvalid, "boom")
    deliver("customer.subscription.updated", stripe_subscription(amount: 900))

    expect(subscription.reload).to have_attributes(status: "active", stripe_price_id: "price_creator")
    expect(subscription.plan.name).to eq("Creator")
  end
end
