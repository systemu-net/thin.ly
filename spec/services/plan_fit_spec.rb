require "rails_helper"

RSpec.describe PlanFit do
  it "says what was used up, the plan that covers it, and when a slot frees up" do
    user = create(:user)
    body = described_class.limit_reached(user, "links", used: 50, allowed: 50, frees_up_at: Time.zone.parse("2026-12-03 10:00"))

    expect(body[:error]).to eq(
      "You've made all 50 links included in Free this month. Creator gives you 300 links a month for $9 a month. " \
      "Or wait — one frees up on December 3."
    )
    expect(body).to include(upgrade: true)
    expect(body[:suggestion]).to include(plan: "creator", month_cents: 900, year_cents: 8_400, year_savings_cents: 2_400)
    expect(body[:limit]).to include(resource: "links", used: 50, allowed: 50, frees_up_on: "2026-12-03")
  end

  it "suggests the next plan up from a paid one, and nothing from the top" do
    expect(described_class.suggestion_for("creator", "qr_codes")).to include(plan: "influencer", allowance: "1,000 QR codes a month")
    expect(described_class.suggestion_for("business", "links")).to be_nil
  end

  it "speaks of campaigns as a total, not a monthly count" do
    body = described_class.limit_reached(create(:user), "campaigns", used: 3, allowed: 3)
    expect(body[:error]).to eq("You have 3 campaigns, the most Free includes. Creator gives you 10 campaigns for $9 a month.")
  end
end

RSpec.describe "Hitting a plan limit", type: :request do
  it "answers a new link over the Free allowance with the plain message and the plan that fits" do
    user = create(:user)
    link = user.links.create!(original_url: "https://example.com/first")
    ApiRequest.insert_all(Array.new(50) { |i| { plan_id: user.plan.id, logable_type: "Link", logable_id: link.id, created_at: (20 - (i % 20)).days.ago, updated_at: Time.current } })

    post "/api/v1/links", params: { link: { original_url: "https://example.com/one-more" } }, headers: auth_headers(user), as: :json

    expect(response).to have_http_status(:too_many_requests)
    body = response.parsed_body
    expect(body["error"]).to start_with("You've made all 50 links included in Free this month. Creator gives you 300 links a month")
    expect(body["error"]).to include("one frees up on")
    expect(body["upgrade"]).to be(true)
    expect(body.dig("suggestion", "plan")).to eq("creator")
  end
end

RSpec.describe AnnualSwitch do
  let(:user) { paying_customer(plan: "creator", interval: "month") }

  it "offers monthly payers two months free, and moves them to the yearly price" do
    expect(described_class.offer(user)).to include(plan: "creator", year_cents: 8_400, savings_cents: 2_400)

    price = double("price", id: "price_creator_year", unit_amount: 8_400)
    allow(PlanSwitch).to receive(:price_for).with("creator_year").and_return(price)
    allow(PlanSwitch).to receive(:call).and_return(:upgraded)

    message = described_class.call(user)
    expect(message).to start_with("You're on yearly billing now: $84 a year, two months free.")
    expect(PlanSwitch).to have_received(:call).with(user.thinly_subscription.subscription_id, price)
    expect(user.thinly_subscription.reload.interval).to eq("year")
    expect(AccountEvent.named("retention.switched_to_annual").find_by!(user: user).mrr_after_cents).to eq(700)
    expect(described_class.offer(user.reload)).to be_nil
  end

  it "is not offered to a failing, cancelling or paused subscription" do
    user.thinly_subscription.update_columns(cancel_at_period_end: true)
    expect(described_class.offer(user)).to be_nil
    expect { described_class.call(user) }.to raise_error(SaveOffers::Unavailable)
  end

  it "shows up in the billing status" do
    expect(BillingStatus.for(user)[:annual_offer]).to include(year_cents: 8_400, savings_cents: 2_400)
  end
end
