require 'rails_helper'

RSpec.describe "CurrentUsers", type: :request do
  describe "GET /api/v1/current_user" do
    let(:user) { create(:user) }
    let(:headers) { auth_headers(user) }
    let(:stripe_customer_id) { '1234' }

    before do
      allow(Stripe::Customer).to receive(:create).and_return(double(id: stripe_customer_id))
    end

    it "returns http success" do
      get "/api/v1/current_user", headers: headers

      expect(response).to have_http_status(:success)
    end

    it "tells the app the AI copy runs used this month, leaving out free alt text" do
      %w[caption plan alt_text].each { |kind| CopilotRun.create!(user: user, kind: kind, model: "claude-opus-5-5") }
      CopilotRun.create!(user: user, kind: "debrief", model: "claude-opus-5-5", created_at: 2.months.ago)

      get "/api/v1/current_user", headers: headers
      expect(response.parsed_body.dig("user", "plan", "features")).to include({ "name" => "ai_runs", "limit" => 30, "used" => 2 })
    end

    it "offers the profile but no builder or page allowance, even for a legacy account" do
      create(:brand_page, user: user)
      get "/api/v1/current_user", headers: headers

      account = response.parsed_body.fetch("user")
      expect(account.fetch("handle")).to eq(user.profile.handle)
      expect(account).not_to have_key("has_landing_pages")
      expect(account.dig("plan", "features").pluck("name")).not_to include("brand_pages")
    end

    it "counts guided campaigns toward the plan, not link groups" do
      2.times { create(:link_campaign, user: user) } # plus the Default group
      create(:link_campaign, :guided, user: user)

      get "/api/v1/current_user", headers: headers
      expect(response.parsed_body.dig("user", "plan", "features")).to include({ "name" => "campaigns", "limit" => 3, "used" => 1 })
    end
  end
end
