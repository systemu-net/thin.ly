require "rails_helper"

# Failed-payment recovery through the real Stripe webhook: one notice when the
# card first fails, none for Stripe's automatic retries, the saved revenue
# recorded when it is fixed, and a newly saved card put to work at once.
RSpec.describe "Stripe webhooks: failed-payment recovery", type: :request do
  let(:user) { paying_customer(plan: "creator", interval: "month").tap { |u| u.update_columns(stripe_id: "cus_recover") } }
  let(:subscription) { user.thinly_subscription }

  before do
    subscription.update_columns(subscription_id: "sub_recover")
    metadata = { "name" => "Creator", "links" => "300", "qr_codes" => "300", "brand_pages" => "3", "campaigns" => "10" }
    allow(Stripe::Product).to receive(:retrieve).and_return(double("product", metadata: double(as_json: metadata), name: "Creator"))
    allow(Stripe::Subscription).to receive(:retrieve) { |_id| Stripe::Subscription.construct_from(stripe_subscription(status: @stripe_status || "past_due")) }
    allow(Stripe::Charge).to receive(:retrieve).and_return(Stripe::Charge.construct_from(payment_method_details: { card: { last4: "4242" } }))
    ActionMailer::Base.deliveries.clear
  end

  def stripe_subscription(status:)
    {
      id: "sub_recover", object: "subscription", customer: "cus_recover", status: status, cancel_at_period_end: false,
      items: { object: "list", data: [ {
        object: "subscription_item", quantity: 1, current_period_start: 1.day.ago.to_i, current_period_end: 29.days.from_now.to_i,
        plan: { object: "plan", product: "prod_creator", interval: "month", amount: 900, nickname: "Creator" },
        price: { object: "price", id: "price_creator", unit_amount: 900, lookup_key: "creator", product: "prod_creator",
                 recurring: { interval: "month", interval_count: 1 } }
      } ] }
    }
  end

  def invoice(attempt: 1)
    {
      id: "in_recover", object: "invoice", customer: "cus_recover", amount_due: 900, amount_paid: 0, currency: "usd",
      attempt_count: attempt, next_payment_attempt: 3.days.from_now.to_i, billing_reason: "subscription_cycle",
      hosted_invoice_url: "https://invoice.stripe.com/i/acct_1/test_recover",
      parent: { subscription_details: { subscription: "sub_recover" } }
    }
  end

  def deliver(type, object)
    event = Stripe::Event.construct_from(id: "evt_#{SecureRandom.hex(8)}", object: "event", type: type, data: { object: object })
    allow(Stripe::Webhook).to receive(:construct_event).and_return(event)
    post "/api/v1/webhooks", params: "{}", headers: { "Content-Type" => "application/json", "Stripe-Signature" => "t=1,v1=sig" }
    expect(response).to have_http_status(:ok)
  end

  it "sends one notice for the first failure and none for Stripe's retries" do
    deliver("invoice.payment_failed", invoice(attempt: 1))
    deliver("invoice.payment_failed", invoice(attempt: 2))

    expect(ActionMailer::Base.deliveries.map(&:subject)).to eq([ "Your thin.ly payment didn't go through — your links still work" ])
    expect(subscription.reload.past_due_since).to be_present
    expect(subscription.dunning).to include("attempts" => 2, "invoice_url" => "https://invoice.stripe.com/i/acct_1/test_recover")
  end

  it "records the revenue kept when the payment goes through, and the cockpit counts it" do
    deliver("invoice.payment_failed", invoice)
    @stripe_status = "active"
    deliver("invoice.paid", invoice.merge(amount_paid: 900, billing_reason: "subscription_cycle"))
    deliver("customer.subscription.updated", stripe_subscription(status: "active"))

    saved = AccountEvent.named("retention.payment_recovered").where(user: user)
    expect(saved.count).to eq(1)
    expect(saved.first.mrr_after_cents).to eq(900)
    expect(subscription.reload.past_due_since).to be_nil

    cockpit = SalesCockpit.call
    expect(cockpit[:saved]).to include(name: "payment_recovered", customers: 1, mrr_cents: 900)
    expect(cockpit[:payment_recovery]).to include(failed: 1, recovered: 1, still_trying: 0, rate: 1.0)
  end

  it "puts a card saved in the billing portal on the failing subscription and retries the invoice" do
    deliver("invoice.payment_failed", invoice)
    allow(Stripe::Subscription).to receive(:update)
    allow(Stripe::Invoice).to receive(:pay)

    deliver("customer.updated", { id: "cus_recover", object: "customer", invoice_settings: { default_payment_method: "pm_fresh" } })

    expect(Stripe::Subscription).to have_received(:update).with("sub_recover", default_payment_method: "pm_fresh")
    expect(Stripe::Invoice).to have_received(:pay).with("in_recover", payment_method: "pm_fresh")
  end

  it "ends recovery when Stripe gives up, counting the loss as a failed payment" do
    deliver("invoice.payment_failed", invoice)
    deliver("customer.subscription.deleted", stripe_subscription(status: "canceled").merge(cancellation_details: { reason: "payment_failed" }))

    expect(subscription.reload).to have_attributes(past_due_since: nil, dunning: {}, mrr_cents: 0)
    expect(AccountEvent.named("mrr.churn").find_by!(user: user).properties).to include("cause" => "failed_payment")
  end
end
