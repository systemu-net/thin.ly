require "rails_helper"

RSpec.describe "Api::V1::SubscriptionChanges", type: :request do
  let(:user) do
    paying_customer(plan: "influencer").tap do |u|
      u.thinly_subscription.update_columns(current_period_end: Time.zone.parse("2026-12-20 12:00"))
    end
  end

  before { allow(Stripe::Subscription).to receive(:update) }

  it "gives the cancel flow the customer's numbers, the reasons and the offers" do
    get "/api/v1/subscription/cancel_options", headers: auth_headers(user)

    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["reasons"].map { |r| r["key"] }).to include("too_expensive", "seasonal", "other")
    expect(body["offers"].keys).to contain_exactly("pause", "discount", "downgrade")
    expect(body["loss"]).to include("links" => 0)
  end

  it "pauses on request and returns the new billing state" do
    post "/api/v1/subscription/save", params: { offer: "pause", months: 1, reason: "not_using" }, headers: auth_headers(user), as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["message"]).to start_with("Paused until")
    expect(response.parsed_body.dig("billing", "status")).to eq("paused")
    expect(response.parsed_body.dig("billing", "paused_until")).to be_present
  end

  it "cancels at the end of the period, and one click keeps the plan again" do
    post "/api/v1/subscription/cancel", params: { reason: "too_expensive" }, headers: auth_headers(user), as: :json
    expect(response.parsed_body.dig("billing", "status")).to eq("canceling")
    expect(response.parsed_body.dig("billing", "ends_on")).to eq("2026-12-20")

    post "/api/v1/subscription/keep", headers: auth_headers(user), as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("billing", "status")).to eq("active")
  end

  it "says plainly when there is nothing to change" do
    post "/api/v1/subscription/keep", headers: auth_headers(user), as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]).to eq("Your plan isn't set to end.")
  end

  it "reports a Stripe failure without pretending the change happened" do
    allow(Stripe::Subscription).to receive(:update).and_raise(Stripe::APIConnectionError.new("timeout"))
    post "/api/v1/subscription/cancel", params: { reason: "other" }, headers: auth_headers(user), as: :json

    expect(response).to have_http_status(:bad_gateway)
    expect(response.parsed_body["error"]).to start_with("Stripe didn't accept that change. Nothing was changed")
    expect(user.thinly_subscription.reload.cancel_at_period_end).to be(false)
  end

  it "cannot be driven with an API key" do
    key = ApiKey.generate!(user: user, name: "agent")
    post "/api/v1/subscription/cancel", params: { reason: "other" }, headers: { "Authorization" => "Bearer #{key.plaintext}" }, as: :json
    expect(response).to have_http_status(:forbidden)
  end

  it "shows the save rate and the reasons in the sales cockpit" do
    post "/api/v1/subscription/save", params: { offer: "pause", months: 1, reason: "seasonal" }, headers: auth_headers(user), as: :json
    other = paying_customer(plan: "creator")
    post "/api/v1/subscription/cancel", params: { reason: "too_expensive" }, headers: auth_headers(other), as: :json

    flow = SalesCockpit.call[:cancel_flow]
    expect(flow).to include(decided: 2, stayed: 1, canceled: 1, rate: 0.5, offers: { "pause" => 1 })
    expect(flow[:reasons].map { |r| r[:label] }).to contain_exactly("I only needed it for a while", "It costs too much")
  end
end
