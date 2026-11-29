require "rails_helper"

RSpec.describe "Api::V1::Sales", type: :request do
  let(:rep) do
    create(:user, role: "sales").tap { |user| user.profile.update!(handle: "maria", display_name: "Maria") }
  end

  def get_cockpit(as:)
    get "/api/v1/sales/cockpit", headers: auth_headers(as)
  end

  describe "who can open it" do
    it "turns away ordinary customers" do
      get_cockpit(as: create(:user))
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to eq("The sales cockpit is for the thin.ly team.")
    end

    it "requires signing in" do
      get "/api/v1/sales/cockpit"
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses API keys, so a leaked key cannot read the customer list" do
      key = ApiKey.generate!(user: rep, name: "test")
      get "/api/v1/sales/cockpit", headers: { "Authorization" => "Bearer #{key.plaintext}" }
      expect(response).to have_http_status(:forbidden)
    end

    it "opens for sales and admin" do
      get_cockpit(as: rep)
      expect(response).to have_http_status(:ok)
      get_cockpit(as: create(:user, role: "admin"))
      expect(response).to have_http_status(:ok)
    end
  end

  describe "the numbers" do
    before do
      travel_to Time.zone.parse("2026-11-26 12:00")
      # An existing customer from before the ledger: counted in MRR, not as new this month.
      old = create(:user)
      old.thinly_subscription.update_columns(status: "active", interval: "month", current_period_start: 3.months.ago)
      old.thinly_subscription.plan.update!(name: "Business")
      RevenueLedger.backfill!

      paying_customer(plan: "creator", at: 5.days.ago)                       # +$9 new
      paying_customer(plan: "influencer", interval: "year", at: 3.days.ago)  # +$24 new ($288 a year)
      leaving = paying_customer(plan: "creator", at: 60.days.ago)            # churned this month
      RevenueLedger.apply!(leaving.thinly_subscription, mrr_cents: 0, status: "canceled", previous_status: "past_due", at: 2.days.ago)
      at_risk = paying_customer(plan: "creator", status: "past_due", at: 50.days.ago)
      at_risk.update_columns(last_seen_at: 1.day.ago)

      referred = create(:user, signup_attribution: { "source" => "ref", "params" => { "ref" => rep.profile.handle } })
      RevenueLedger.apply!(referred.thinly_subscription.tap { |s| s.update_columns(status: "active", interval: "month") },
                           mrr_cents: 2_900, status: "active", at: 1.day.ago)
    end

    after { travel_back }

    it "adds up MRR, the goal pace and the month's movements, leaving backfilled revenue out of 'new'" do
      get_cockpit(as: rep)
      body = response.parsed_body

      # Business 9_900 + Creator 900 + Influencer/yr 2_400 + past-due Creator 900 + referred Influencer 2_900
      expect(body.dig("revenue", "mrr_cents")).to eq(17_000)
      expect(body.dig("revenue", "paying_customers")).to eq(5)
      expect(body.dig("revenue", "at_risk_mrr_cents")).to eq(900)
      expect(body.dig("goal", "target_arr_cents")).to eq(100_000_000)
      expect(body.dig("goal", "arr_cents")).to eq(17_000 * 12)
      expect(body.dig("goal", "target_date")).to eq("2027-11-30")

      movements = body["movements"]
      expect(movements.dig("new", "mrr_cents")).to eq(900 + 2_400 + 2_900)
      expect(movements.dig("new", "customers")).to eq(3)
      expect(movements.dig("churn_failed_payment", "mrr_cents")).to eq(-900)
      expect(movements.dig("churn_chose_to_leave", "customers")).to eq(0)
      expect(movements["net_mrr_cents"]).to eq(900 + 2_400 + 2_900 - 900)
      expect(body["notes"].join).to include("left out of \"last 30 days\"")
    end

    it "lists the past-due customer to save and credits the rep" do
      get_cockpit(as: rep)
      body = response.parsed_body

      expect(body["save_list"].map { |row| row["reasons"].map { |r| r["code"] } }).to include([ "payment_failing", "no_clicks" ]).or include([ "payment_failing" ])
      maria = body["reps"].find { |row| row["handle"] == "maria" }
      expect(maria).to include("signups" => 1, "paying_customers" => 1, "mrr_cents" => 2_900)
      expect(maria["referral_link"]).to end_with("/register?ref=maria")
      expect(body["me"]).to include("handle" => "maria", "role" => "sales")
    end

    it "reports the pages that earn and who uses landing pages, with membership fees in the page fee" do
      support = create_paid_support(make_creator_ready(create(:user)), amount_cents: 1_000, paid_at: 2.days.ago)
      profile = make_members_creator(create(:user), handle: "lena")
      MembershipPayment.create!(membership: create_membership(profile), stripe_invoice_id: "in_cockpit",
                                amount_cents: 700, fee_cents: 35, currency: "EUR", paid_at: 1.day.ago)
      create(:brand_page, user: create(:user))

      get_cockpit(as: rep)
      body = response.parsed_body

      expect(body["earning_pages"]).to include("pages" => 2, "paid_cents" => 1_700, "fee_cents" => support.platform_fee_cents + 35)
      expect(body.dig("revenue", "support_fees_last_30_days_cents")).to eq(support.platform_fee_cents + 35)
      expect(body["landing_pages"]).to include("accounts" => 1, "in_use" => 1, "customers" => [])
      expect(body["notes"].join).to include("Some money paid to pages was in EUR")
    end
  end

  describe "POST /api/v1/sales/contacts" do
    it "marks who reached out, and the cockpit shows it on the customer's row" do
      customer = paying_customer(plan: "creator", status: "past_due")
      customer.update_columns(last_seen_at: 1.day.ago)

      post "/api/v1/sales/contacts", params: { user_id: customer.id, kind: "save", note: "Called, will update card" },
                                     headers: auth_headers(rep), as: :json
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["contacted"]).to include("by" => "maria", "kind" => "save", "note" => "Called, will update card")

      get_cockpit(as: rep)
      row = response.parsed_body["save_list"].find { |item| item["user_id"] == customer.id }
      expect(row["contacted"]).to include("by" => "maria")
    end

    # In production the app has no flash middleware, so a CSRF check that fails
    # on this token-authenticated API raised NoMethodError (request.flash=) and
    # answered 500. Tests load flash, so the check is made to fail loudly here.
    it "never runs the browser CSRF check on this token-authenticated API" do
      customer = create(:user)
      ActionController::Base.allow_forgery_protection = true
      allow_any_instance_of(Api::V1::SalesController).to receive(:handle_unverified_request)
        .and_raise("the CSRF check ran on a token-authenticated endpoint")

      post "/api/v1/sales/contacts", params: { user_id: customer.id, kind: "lead" }, headers: auth_headers(rep), as: :json
      expect(response).to have_http_status(:created)
    ensure
      ActionController::Base.allow_forgery_protection = false
    end

    it "is staff-only too" do
      post "/api/v1/sales/contacts", params: { user_id: rep.id }, headers: auth_headers(create(:user)), as: :json
      expect(response).to have_http_status(:forbidden)
    end
  end
end
