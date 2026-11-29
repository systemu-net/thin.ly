require "rails_helper"

RSpec.describe "GET /api/v1/billing and the card-update link", type: :request do
  it "tells a Free account it is on Free" do
    user = create(:user)
    get "/api/v1/billing", headers: auth_headers(user)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("plan" => "free", "status" => "free", "price_cents" => 0, "past_due" => nil, "perks" => [])
  end

  it "shows a paying customer what they pay and when it renews" do
    user = paying_customer(plan: "influencer", interval: "year")
    user.thinly_subscription.update_columns(current_period_end: Time.zone.parse("2027-03-01"))
    get "/api/v1/billing", headers: auth_headers(user)

    expect(response.parsed_body).to include(
      "plan" => "influencer", "plan_label" => "Influencer", "interval" => "year", "status" => "active",
      "price_cents" => 28_800, "renews_on" => "2027-03-01", "ends_on" => nil
    )
    expect(response.parsed_body["perks"]).to include("the verified badge on your page")
  end

  it "shows a failing payment with the amount, the next try and the invoice to pay" do
    user = paying_customer(plan: "creator", status: "past_due")
    user.thinly_subscription.update_columns(past_due_since: 2.days.ago, dunning: {
      "amount_cents" => 900, "currency" => "USD", "invoice_url" => "https://invoice.stripe.com/i/x", "next_attempt_at" => "2026-12-01T15:00:00Z"
    })
    get "/api/v1/billing", headers: auth_headers(user)

    body = response.parsed_body
    expect(body["status"]).to eq("past_due")
    expect(body["renews_on"]).to be_nil # the renewal is what is failing
    expect(body["past_due"]).to include("amount_cents" => 900, "invoice_url" => "https://invoice.stripe.com/i/x",
                                        "next_attempt_at" => "2026-12-01T15:00:00Z")
  end

  it "opens the billing portal straight on the card form and comes back to the billing page" do
    user = create(:user, stripe_id: "cus_portal")
    allow(Stripe::BillingPortal::Session).to receive(:create).and_return(double(url: "https://billing.stripe.com/p/session/x"))

    post "/api/v1/billings", params: { flow: "payment_method_update" }, headers: auth_headers(user), as: :json

    expect(response.parsed_body["url"]).to eq("https://billing.stripe.com/p/session/x")
    expect(Stripe::BillingPortal::Session).to have_received(:create).with(
      hash_including(customer: "cus_portal", flow_data: { type: "payment_method_update" },
                     return_url: a_string_ending_with("/settings/billing?updated=card"))
    )
  end

  it "ignores a portal screen it does not know" do
    user = create(:user, stripe_id: "cus_portal")
    allow(Stripe::BillingPortal::Session).to receive(:create).and_return(double(url: "https://billing.stripe.com/p/session/y"))

    post "/api/v1/billings", params: { flow: "subscription_cancel" }, headers: auth_headers(user), as: :json
    expect(Stripe::BillingPortal::Session).to have_received(:create).with(hash_excluding(:flow_data))
  end

  it "requires signing in" do
    get "/api/v1/billing"
    expect(response).to have_http_status(:unauthorized)
  end
end
