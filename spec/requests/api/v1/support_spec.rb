require "rails_helper"

RSpec.describe "thin.ly Support API", type: :request do
  let!(:user) { create(:user) }
  let(:headers) { auth_headers(user) }
  let(:profile) { user.profile }

  before { profile.update!(handle: "alexrivera", display_name: "Alex Rivera") }

  describe "with the feature switched off (the default)" do
    it "still shows the creator their settings, marked unavailable" do
      get "/api/v1/support", headers: headers

      expect(response).to have_http_status(:ok)
      expect(json).to include("platform_enabled" => false, "live" => false, "account" => { "connected" => false })
      expect(json["page"]).to include("enabled" => false, "unit_name" => "coffee", "unit_price_cents" => 500)
    end

    it "does not reach Stripe to connect an account" do
      expect(Stripe::StripeClient).not_to receive(:new)

      post "/api/v1/support/connect", headers: headers

      expect(response).to have_http_status(:service_unavailable)
      expect(json["error"]).to include("not switched on")
    end

    it "does not let a page be switched on" do
      patch "/api/v1/support", params: { page: { enabled: true } }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["errors"].first).to include("not switched on")
    end

    it "offers nothing on the public profile and refuses a checkout" do
      CreatorAccount.create!(user: user, stripe_account_id: "acct_1", charges_enabled: true, details_submitted: true)
      profile.create_support_page!(enabled: true)
      expect(Stripe::Checkout::Session).not_to receive(:create)

      get "/api/v1/profiles/alexrivera"
      expect(json).to include("support" => nil)

      post "/api/v1/profiles/alexrivera/support", params: { quantity: 1 }, as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(Support.count).to eq(0)
    end
  end

  describe "production creator payments" do
    before do
      allow(Rails.env).to receive(:production?).and_return(true)
      ENV["SUPPORT_PAYMENTS_ENABLED"] = "true"
      ENV["STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET"] = SupportPaymentsHelpers::CONNECT_SECRET
      ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_plans"
      ENV["LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_levelcode"
      ENV["STRIPE_SECRET_KEY"] = "sk_live_platform"
      ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "rk_live_levelcode"
      ENV["STRIPE_SPLIT"] = "true"
      StripeAccounts.verify!
      stub_checkout_session_create
    end

    it "does not onboard or charge on the shared account even if the switch is on" do
      ENV.delete("STRIPE_SPLIT")
      expect(Stripe::StripeClient).not_to receive(:new)
      post "/api/v1/support/connect", headers: headers
      expect(response).to have_http_status(:service_unavailable)

      make_creator_ready(user)
      post "/api/v1/profiles/alexrivera/support", params: { quantity: 1 }, as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(last_checkout).to be_nil
    end

    it "requires a distinct Connect secret and an unfrozen platform" do
      expect(SupportPayments.enabled?).to be(true)
      ENV["THINLY_BILLING_FROZEN"] = "true"
      expect(SupportPayments.enabled?).to be(false)
      ENV.delete("THINLY_BILLING_FROZEN")
      [ nil, "whsec_plans", "whsec_levelcode" ].each do |secret|
        ENV["STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET"] = secret
        expect(SupportPayments.enabled?).to be(false)
      end
    end

    it "credits a multiplayer goal once on verified live payment and removes a full refund" do
      page = make_creator_ready(user, goal_title: "IronVane network multiplayer", goal_amount_cents: 50_000)
      post "/api/v1/profiles/alexrivera/support", params: { quantity: 3 }, as: :json
      expect(response).to have_http_status(:created)
      support = page.supports.sole
      account = user.creator_account.stripe_account_id
      expect(last_checkout[:options][:stripe_account]).to eq(account)
      expect(last_checkout[:params][:payment_intent_data][:application_fee_amount]).to eq(75)
      expect(page.goal_raised_cents).to eq(0)

      event = post_connect_event("checkout.session.completed", session_payload(support), account: account)
      expect(response).to have_http_status(:ok)
      expect(ProcessedStripeEvent.exists?(stripe_event_id: event)).to be(false)
      expect(page.goal_raised_cents).to eq(0)

      2.times { post_connect_event("checkout.session.completed", session_payload(support), account: account, livemode: true) }
      expect(page.goal_raised_cents).to eq(1_500)
      ENV.delete("SUPPORT_PAYMENTS_ENABLED")
      refund = { id: "ch_1", amount: 1_500, amount_refunded: 1_500, refunded: true, payment_intent: support.reload.stripe_payment_intent_id }
      post_connect_event("charge.refunded", refund, account: account, livemode: true)
      expect(page.goal_raised_cents).to eq(0)
      expect(support.reload).to be_refunded
    end
  end

  describe "the creator's side" do
    before { enable_support_payments }

    it "requires an account" do
      get "/api/v1/support"
      expect(response).to have_http_status(:unauthorized)
    end

    describe "connecting Stripe" do
      let(:account_id) { "acct_ironvane" }
      let(:requests) { [] }
      let(:stripe_account) do
        {
          id: account_id, object: "v2.core.account", livemode: false, applied_configurations: [ "merchant" ],
          configuration: { merchant: { applied: true, capabilities: {
            card_payments: { status: "active" }, stripe_balance: { payouts: { status: "active" } }
          } } },
          requirements: { entries: [] }, defaults: { currency: "usd" }, identity: { country: "US" }
        }
      end
      let(:account_link) do
        { object: "v2.core.account_link", account: account_id, livemode: false, url: "https://connect.stripe.com/setup/s/abc" }
      end

      before do
        ENV["STRIPE_SECRET_KEY"] = "sk_test_thinly"
        ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
        ENV["STRIPE_SPLIT"] = "true"
        # Exercise the installed SDK's JSON encoder, query and auth headers;
        # replace only the network transport.
        transport = instance_double(Stripe::ConnectionManager)
        allow(Stripe::APIRequestor).to receive(:default_connection_manager).and_return(transport)
        allow(transport).to receive(:execute_request) do |method, url, body:, headers:, query:|
          path = URI(url).path
          requests << { method: method, path: path, headers: headers, params: body && JSON.parse(body, symbolize_names: true), query: query }
          payload = case [ method, path ]
          when [ :post, "/v2/core/accounts" ], [ :get, "/v2/core/accounts/#{account_id}" ] then stripe_account
          when [ :post, "/v2/core/account_links" ] then account_link
          else raise "Unexpected Stripe request: #{method} #{path}"
          end
          response = Net::HTTPOK.new("1.1", "200", "OK")
          allow(response).to receive(:body).and_return(payload.to_json)
          response
        end
      end

      it "creates a full-Dashboard v2 merchant on thin.ly without changing shared billing settings" do
        defaults = [ Stripe.api_key, Stripe.api_version, StripeAccounts.levelcode_opts ]
        post "/api/v1/support/connect", headers: headers

        expect(response).to have_http_status(:ok)
        expect(json).to eq("url" => "https://connect.stripe.com/setup/s/abc")
        expect(requests.first[:params]).to eq(
          contact_email: user.email, metadata: { user_id: user.id.to_s }, dashboard: "full",
          defaults: { responsibilities: { fees_collector: "stripe", losses_collector: "stripe" } },
          configuration: { merchant: {} }
        )
        expect(requests.first[:headers]["Idempotency-Key"]).to eq("thinly-support-account-v2-#{user.id}")
        requests.each do |request|
          expect(request[:headers]).to include("Stripe-Version" => "2026-12-16.endive", "Content-Type" => "application/json",
                                              "Authorization" => "Bearer sk_test_thinly")
          expect(request[:headers]).not_to have_key("Stripe-Account")
        end
        expect([ Stripe.api_key, Stripe.api_version, StripeAccounts.levelcode_opts ]).to eq(defaults)
        expect(user.reload.creator_account).to have_attributes(stripe_account_id: account_id, ready?: false)
      end

      it "reuses a previously connected account and only sends the owner back to earnings" do
        CreatorAccount.create!(user: user, stripe_account_id: account_id)
        post "/api/v1/support/connect", params: { account: "acct_other", return_url: "https://example.org" }, headers: headers

        expect(requests.sole[:params]).to eq(
          account: account_id, use_case: { type: "account_onboarding", account_onboarding: {
            refresh_url: "#{SupportPayments.app_host}/earnings?connect=refresh",
            return_url: "#{SupportPayments.app_host}/earnings?connect=done"
          } }
        )
      end

      it "creates the Stripe account once, however often onboarding is reopened" do
        3.times { post "/api/v1/support/connect", headers: headers }

        expect(requests.map { |r| r[:path] }).to eq([ "/v2/core/accounts" ] + [ "/v2/core/account_links" ] * 3)
        expect(requests.last(3).map { |r| r[:headers].fetch("Idempotency-Key") }.uniq.size).to eq(3)
        expect(CreatorAccount.count).to eq(1)
      end

      it "never falls back to the shared credentials or uses a live key in a sandbox" do
        allow(StripeAccounts).to receive(:credential).with(:stripe_secret_key).and_return("sk_test_shared")
        [ nil, "sk_live_thinly", "sk_test_levelcode" ].each do |key|
          ENV["STRIPE_SECRET_KEY"] = key
          post "/api/v1/support/connect", headers: headers
          expect(response).to have_http_status(:service_unavailable)
        end
        ENV.delete("STRIPE_SPLIT")
        ENV["STRIPE_SECRET_KEY"] = "sk_test_shared"
        post "/api/v1/support/connect", headers: headers
        expect(response).to have_http_status(:service_unavailable)
        expect(requests).to be_empty
      end

      it "rejects a response in the wrong mode without persisting an account" do
        stripe_account[:livemode] = true
        post "/api/v1/support/connect", headers: headers

        expect(response).to have_http_status(:service_unavailable)
        expect(user.reload.creator_account).to be_nil
      end

      it "rejects a link for a different account and reuses the original merchant on retry" do
        account_link[:account] = "acct_other"
        post "/api/v1/support/connect", headers: headers
        expect(response).to have_http_status(:service_unavailable)
        expect(json).not_to have_key("url")
        account_link[:account] = account_id
        post "/api/v1/support/connect", headers: headers
        expect(response).to have_http_status(:ok)
        expect(requests.count { |request| request[:path] == "/v2/core/accounts" }).to eq(1)
      end

      describe "refreshing the account" do
        before { CreatorAccount.create!(user: user, stripe_account_id: account_id) }

        it "requests the merchant, requirements, currency and country from v2" do
          post "/api/v1/support/connect/refresh", headers: headers

          expect(requests.sole[:headers]["Authorization"]).to eq("Bearer sk_test_thinly")
          expect(URI.decode_www_form(requests.sole[:query]).to_h).to eq(
            "include[0]" => "configuration.merchant", "include[1]" => "requirements", "include[2]" => "defaults", "include[3]" => "identity"
          )
          expect(json).to eq("connected" => true, "charges_enabled" => true, "payouts_enabled" => true,
                             "details_submitted" => true, "country" => "US", "ready" => true)
        end

        it "does not trust a browser return or overdue IronVane sandbox account for checkout" do
          profile.create_support_page!(enabled: true)
          stripe_account[:configuration][:merchant][:capabilities] = {}
          stripe_account[:requirements] = { summary: { minimum_deadline: { status: "past_due" } } }
          post "/api/v1/support/connect/refresh", params: { ready: true }, headers: headers
          expect(json).to include("ready" => false, "charges_enabled" => false, "details_submitted" => false, "payouts_enabled" => false)

          expect(Stripe::Checkout::Session).not_to receive(:create)
          post "/api/v1/profiles/alexrivera/support", params: { quantity: 2 }, as: :json
          expect(response).not_to be_successful
          expect(Support.count).to eq(0)
        end

        it "keeps a restricted merchant disabled even with no outstanding requirements" do
          stripe_account[:configuration][:merchant][:capabilities][:card_payments][:status] = "restricted"
          post "/api/v1/support/connect/refresh", headers: headers
          expect(json).to include("charges_enabled" => false, "payouts_enabled" => true, "ready" => false)
        end

        it "blocks a closed merchant and never infers readiness from missing or due requirements" do
          [ nil, { summary: { minimum_deadline: { status: "currently_due" } } },
            { entries: [ { minimum_deadline: { status: "past_due" } } ] } ].each do |requirements|
            stripe_account[:requirements] = requirements
            post "/api/v1/support/connect/refresh", headers: headers
            expect(json).to include("charges_enabled" => true, "details_submitted" => false, "ready" => false)
          end
          stripe_account.merge!(closed: true, requirements: { entries: [] })
          post "/api/v1/support/connect/refresh", headers: headers
          expect(json).to include("charges_enabled" => false, "payouts_enabled" => false, "ready" => false)
        end

        it "routes IronVane support to the refreshed creator and reverses the goal credit on refund" do
          stub_checkout_session_create
          ENV["STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET"] = SupportPaymentsHelpers::CONNECT_SECRET
          profile.update!(handle: "ironcave")
          stripe_account[:requirements] = { summary: { minimum_deadline: { status: "eventually_due" } } }
          post "/api/v1/support/connect/refresh", headers: headers
          expect(json["ready"]).to be(true)

          page = profile.create_support_page!(enabled: true, goal_title: "IronVane network multiplayer", goal_amount_cents: 50_000)
          post "/api/v1/profiles/ironcave/support", params: { quantity: 2 }, as: :json
          expect(response).to have_http_status(:created)
          expect(last_checkout[:options][:stripe_account]).to eq(account_id)
          expect(last_checkout[:params][:payment_intent_data][:application_fee_amount]).to eq(50)
          support = page.supports.sole
          expect(page.goal_raised_cents).to eq(0)
          2.times { post_connect_event("checkout.session.completed", session_payload(support), account: account_id, id: "evt_ironvane") }
          expect(page.goal_raised_cents).to eq(1_000)

          refund = { id: "ch_ironvane", amount: 1_000, amount_refunded: 1_000, refunded: true, payment_intent: support.reload.stripe_payment_intent_id }
          post_connect_event("charge.refunded", refund, account: account_id)
          expect(page.goal_raised_cents).to eq(0)
          expect(support.reload).to be_refunded
        end

        it "rejects a mismatched merchant and handles Stripe errors without exposing details" do
          stripe_account[:id] = "acct_other"
          post "/api/v1/support/connect/refresh", headers: headers
          expect(response).to have_http_status(:service_unavailable)
          expect(user.reload.creator_account).not_to be_ready

          allow(Stripe::StripeClient).to receive(:new).and_raise(Stripe::APIConnectionError.new("private detail"))
          post "/api/v1/support/connect/refresh", headers: headers
          expect(response).to have_http_status(:service_unavailable)
          expect(json["error"]).to include("could not reach Stripe")
          expect(response.body).not_to include("private detail")
        end

        it "prices an untouched page in the account's own currency" do
          profile.create_support_page!
          stripe_account[:defaults][:currency] = "eur"
          stripe_account[:identity][:country] = "DE"

          post "/api/v1/support/connect/refresh", headers: headers

          expect(profile.support_page.reload.currency).to eq("EUR")
        end

        it "answers not-connected for a creator who has not started" do
          CreatorAccount.delete_all

          post "/api/v1/support/connect/refresh", headers: headers

          expect(json).to eq("connected" => false)
        end
      end
    end

    describe "the page" do
      it "cannot be switched on before Stripe says the account can take payments" do
        CreatorAccount.create!(user: user, stripe_account_id: "acct_1", charges_enabled: false, details_submitted: true)

        patch "/api/v1/support", params: { page: { enabled: true } }, headers: headers, as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(json["errors"].first).to include("Connect your Stripe account first")
        expect(profile.reload.support_page).to be_nil
      end

      it "can be set up before connecting, as long as it stays off" do
        patch "/api/v1/support", params: { page: { unit_name: "pizza", unit_emoji: "🍕", unit_price_cents: 800 } }, headers: headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(json["page"]).to include("unit_name" => "pizza", "unit_emoji" => "🍕", "unit_price_cents" => 800, "enabled" => false)
      end

      it "switches on once the account is ready, and reports itself live" do
        make_creator_ready(user).update!(enabled: false)

        patch "/api/v1/support", headers: headers, as: :json,
              params: { page: { enabled: true, headline: "Fuel the next video", suggested_quantities: [ 1, 2, 5 ],
                                goal_title: "New microphone", goal_amount_cents: 50_000, thank_you_message: "You are the best." } }

        expect(response).to have_http_status(:ok)
        expect(json).to include("live" => true)
        expect(json["page"]).to include(
          "enabled" => true, "headline" => "Fuel the next video", "suggested_quantities" => [ 1, 2, 5 ],
          "goal_title" => "New microphone", "goal_amount_cents" => 50_000, "thank_you_message" => "You are the best."
        )
        expect(json["page"]["public_url"]).to end_with("/@alexrivera")
        expect(profile.reload.support_page.goal_started_at).to be_within(5.seconds).of(Time.current)
      end

      it "lets creators draft a funding message, publish it with the card and clear it without restarting the goal" do
        page = make_creator_ready(user, enabled: false, goal_amount_cents: 50_000)
        started = page.reload.goal_started_at
        message = "Your tips cover studio time.\nNext up: a live acoustic set."
        patch "/api/v1/support", headers: headers, as: :json,
              params: { page: { support_message: "  #{message}  ", thank_you_message: "Private thanks" } }
        expect(json.dig("page", "support_message")).to eq(message)
        get "/api/v1/profiles/alexrivera"
        expect(json["support"]).to be_nil

        patch "/api/v1/support", headers: headers, as: :json, params: { page: { enabled: true } }
        get "/api/v1/profiles/alexrivera"
        expect(json.dig("support", "support_message")).to eq(message)
        expect(json["support"]).not_to have_key("thank_you_message")

        patch "/api/v1/support", headers: headers, as: :json, params: { page: { support_message: "x" * 241 } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(page.reload.support_message).to eq(message)
        patch "/api/v1/support", headers: headers, as: :json, params: { page: { support_message: "  " } }
        expect(json.dig("page", "support_message")).to be_nil
        expect(page.reload.goal_started_at).to eq(started)
      end

      it "explains a setting it will not accept" do
        patch "/api/v1/support", params: { page: { unit_price_cents: 50 } }, headers: headers, as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(json["errors"].join).to include("Unit price")
      end

      it "ignores fields a creator has no business setting" do
        patch "/api/v1/support", params: { page: { profile_id: create(:user).profile.id, goal_started_at: 1.year.ago } }, headers: headers, as: :json

        expect(profile.reload.support_page).to have_attributes(profile_id: profile.id, goal_started_at: nil)
      end
    end

    describe "fees" do
      it "shows what thin.ly takes on this plan and what the next plan would take" do
        get "/api/v1/support", headers: headers
        expect(json["fee"]).to eq("tier" => "free", "bps" => 500, "percent" => 5.0, "next" => { "tier" => "creator", "bps" => 300, "percent" => 3.0 })

        user.plan.update!(name: "Business")
        get "/api/v1/support", headers: headers
        expect(json["fee"]).to eq("tier" => "business", "bps" => 0, "percent" => 0.0, "next" => nil)
      end
    end

    describe "earnings and where they came from" do
      include ActiveSupport::Testing::TimeHelpers

      let(:page) { make_creator_ready(user) }
      let(:campaign) { launch_campaign(user) }
      let(:channel) { campaign.channels.find_by!(key: "reddit_ads") }
      let(:bio_link) { create(:link, user: user, title: "Instagram bio") }

      before do
        page.update!(goal_title: "Mic", goal_amount_cents: 20_000)
        create_paid_support(page, amount_cents: 2_000, campaign_channel: channel, link_campaign: campaign, link: channel.links.first)
        create_paid_support(page, amount_cents: 3_000, campaign_channel: channel, link_campaign: campaign, link: channel.links.first)
        create_paid_support(page, amount_cents: 1_500, link: bio_link, link_campaign_id: bio_link.link_campaign_id)
        create_paid_support(page, amount_cents: 500, utm: { "source" => "newsletter" })
        create_paid_support(page, amount_cents: 700, referrer: "https://www.youtube.com/watch?v=1")
        create_paid_support(page, amount_cents: 900)
        create_paid_support(page, amount_cents: 4_000, paid_at: 45.days.ago)
        create_pending_support(page, amount_cents: 9_900)
        create_paid_support(page, amount_cents: 600).update!(status: "refunded")
      end

      it "adds up only money that was really paid and kept" do
        get "/api/v1/support", headers: headers

        expect(json["earnings"]).to eq(
          "total_cents" => 12_600, "last_30_days_cents" => 8_600, "previous_30_days_cents" => 4_000,
          "supporters_count" => 7, "goal_raised_cents" => 8_600,
          "members" => { "count" => 0, "paid_cents" => 0, "last_30_days_cents" => 0, "previous_30_days_cents" => 0 }
        )
      end

      it "says which channel, link, tag or site the money came through, biggest first" do
        get "/api/v1/support", headers: headers

        expect(json["sources"]).to eq([
          { "kind" => "channel", "label" => "Reddit Ads · #{campaign.name}", "amount_cents" => 5_000, "supporters" => 2, "members" => 0, "link_id" => nil, "campaign_id" => campaign.id },
          { "kind" => "direct", "label" => "Direct", "amount_cents" => 4_900, "supporters" => 2, "members" => 0, "link_id" => nil, "campaign_id" => nil },
          { "kind" => "link", "label" => "Instagram bio", "amount_cents" => 1_500, "supporters" => 1, "members" => 0, "link_id" => bio_link.id, "campaign_id" => bio_link.link_campaign_id },
          { "kind" => "referrer", "label" => "youtube.com", "amount_cents" => 700, "supporters" => 1, "members" => 0, "link_id" => nil, "campaign_id" => nil },
          { "kind" => "utm", "label" => "newsletter", "amount_cents" => 500, "supporters" => 1, "members" => 0, "link_id" => nil, "campaign_id" => nil }
        ])
      end

      it "never shows another creator's money" do
        get "/api/v1/support", headers: auth_headers(create(:user))

        expect(json["earnings"]).to include("total_cents" => 0, "supporters_count" => 0)
        expect(json["sources"]).to eq([])
      end
    end

    describe "supporters" do
      let(:page) { make_creator_ready(user) }

      it "lists paid and refunded support, newest first, with where each came from" do
        old = create_paid_support(page, amount_cents: 500, supporter_name: "Old", paid_at: 3.days.ago)
        recent = create_paid_support(page, amount_cents: 1_500, supporter_name: "Recent", message: "Love the show",
                                           utm: { "source" => "newsletter" })
        create_pending_support(page, supporter_name: "Never paid")
        create_paid_support(page, supporter_name: "Refunded", paid_at: 5.days.ago).update!(status: "refunded")

        get "/api/v1/support/supporters", headers: headers

        expect(json["supporters"].map { |s| s["name"] }).to eq(%w[Recent Old Refunded])
        expect(json["supporters"].first).to include(
          "id" => recent.id, "email" => "fan@example.com", "amount_cents" => 1_500, "currency" => "USD", "quantity" => 3,
          "message" => "Love the show", "private" => false, "hidden" => false, "status" => "paid",
          "source" => { "kind" => "utm", "label" => "newsletter" }, "reply" => nil, "replied_at" => nil
        )
        expect(json["supporters"].last["status"]).to eq("refunded")
        expect(json["pagination"]).to eq("count" => 3, "page" => 1, "pages" => 1, "next" => nil, "prev" => nil)
        expect(old.reload.status).to eq("paid")
      end

      it "pages through them 25 at a time" do
        27.times { |i| create_paid_support(page, supporter_name: "Fan #{i}", paid_at: i.minutes.ago) }

        get "/api/v1/support/supporters", params: { page: 2 }, headers: headers

        expect(json["supporters"].size).to eq(2)
        expect(json["pagination"]).to include("count" => 27, "page" => 2, "pages" => 2, "prev" => 1, "next" => nil)
      end

      it "lets the creator reply and hide" do
        support = create_paid_support(page)

        patch "/api/v1/support/supporters/#{support.id}", params: { reply: "  Thank you so much!  ", hidden: true }, headers: headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(json).to include("reply" => "Thank you so much!", "hidden" => true)
        expect(support.reload.replied_at).to be_within(5.seconds).of(Time.current)

        patch "/api/v1/support/supporters/#{support.id}", params: { reply: "" }, headers: headers, as: :json
        expect(support.reload).to have_attributes(reply: nil, replied_at: nil, hidden: true)
      end

      it "cannot touch another creator's supporter" do
        theirs = create_paid_support(make_creator_ready(create(:user)))

        patch "/api/v1/support/supporters/#{theirs.id}", params: { hidden: true }, headers: headers, as: :json

        expect(response).to have_http_status(:not_found)
        expect(theirs.reload.hidden).to be(false)
      end
    end
  end

  describe "the public page" do
    before { enable_support_payments }

    def public_support
      get "/api/v1/profiles/alexrivera"
      json["support"]
    end

    it "offers nothing until the page is on AND the account can take payments" do
      expect(public_support).to be_nil

      page = profile.create_support_page!(enabled: true)
      expect(public_support).to be_nil

      account = CreatorAccount.create!(user: user, stripe_account_id: "acct_1", charges_enabled: true, details_submitted: false)
      expect(public_support).to be_nil

      account.update!(details_submitted: true)
      expect(public_support).to include("unit_name" => "coffee", "unit_price_cents" => 500)

      page.update!(enabled: false)
      expect(public_support).to be_nil
    end

    it "offers nothing on a private profile" do
      make_creator_ready(user)
      profile.update!(privacy: profile.privacy.merge("is_public" => false))

      expect(public_support).to be_nil
      expect(json).to include("private" => true)
    end

    it "describes what a visitor can buy" do
      make_creator_ready(user, unit_name: "pizza", unit_emoji: "🍕", unit_price_cents: 800, headline: "Feed the podcast",
                               suggested_quantities: [ 1, 2, 4 ], allow_custom_amount: false)

      expect(public_support).to eq(
        "unit_name" => "pizza", "unit_emoji" => "🍕", "unit_price_cents" => 800, "currency" => "USD",
        "suggested_quantities" => [ 1, 2, 4 ], "allow_custom_amount" => false,
        "min_amount_cents" => 100, "max_amount_cents" => 200_000, "headline" => "Feed the podcast",
        "support_message" => nil, "goal" => nil, "supporters_count" => 0, "recent" => [], "recent_total" => 0
      )
    end

    it "shows the goal with what has been raised since it was set" do
      page = make_creator_ready(user)
      create_paid_support(page, amount_cents: 9_900)
      page.update!(goal_title: "New microphone", goal_amount_cents: 50_000)
      create_paid_support(page, amount_cents: 12_000)
      create_pending_support(page, amount_cents: 30_000)

      expect(public_support["goal"]).to eq("title" => "New microphone", "amount_cents" => 50_000, "raised_cents" => 12_000, "pct" => 0.24)
      expect(public_support["supporters_count"]).to eq(2)
    end

    describe "the supporter wall" do
      let(:page) { make_creator_ready(user) }

      before do
        create_paid_support(page, supporter_name: "Dana", message: "Great episode", quantity: 3, paid_at: 3.hours.ago)
              .update!(reply: "Thank you Dana!")
        create_paid_support(page, supporter_name: "Private Pat", message: "keep this quiet", is_private: true, paid_at: 2.hours.ago)
              .update!(reply: "A private thank you")
        create_paid_support(page, supporter_name: "Hidden Hal", message: "spam", hidden: true, paid_at: 1.hour.ago)
        create_paid_support(page, message: "no name given", paid_at: 30.minutes.ago)
        create_pending_support(page, supporter_name: "Never paid")
      end

      it "shows recent paid supporters, newest first" do
        expect(public_support["recent"].map { |r| r["name"] }).to eq(%w[Someone Someone Dana])
        expect(public_support["recent"].last).to include("name" => "Dana", "quantity" => 3, "message" => "Great episode", "reply" => "Thank you Dana!")
        expect(public_support["recent_total"]).to eq(3)
      end

      it "gives each entry a stable key that does not reveal the row id" do
        keys = public_support["recent"].map { |r| r["key"] }

        expect(keys).to all(match(/\A\h{16}\z/))
        expect(keys.uniq.size).to eq(3)
        expect(keys).not_to include(*Support.pluck(:id).map(&:to_s))
        expect(public_support["recent"].map { |r| r["key"] }).to eq(keys)
      end

      it "keeps a private supporter's name, message and reply to the creator" do
        private_row = public_support["recent"][1]

        expect(private_row).to include("name" => "Someone", "message" => nil, "reply" => nil)
        [ "Private Pat", "keep this quiet", "A private thank you" ].each do |secret|
          expect(response.body).not_to include(secret)
        end
      end

      it "leaves out what the creator hid, and never an email address" do
        expect(response_body_for_profile).not_to include("Hidden Hal")
        expect(response_body_for_profile).not_to include("fan@example.com")
        expect(response_body_for_profile).not_to include("Never paid")
      end

      it "shows no wall at all when the creator turned it off, but still counts supporters" do
        page.update!(show_supporters: false)

        expect(public_support).to include("recent" => [], "recent_total" => 0, "supporters_count" => 4)
      end

      def response_body_for_profile
        get "/api/v1/profiles/alexrivera"
        response.body
      end
    end

    describe "the rest of the wall, a page at a time" do
      let(:page) { make_creator_ready(user) }

      def wall(**query)
        get "/api/v1/profiles/alexrivera/support/supporters", params: query
        json
      end

      before do
        12.times do |i|
          create_paid_support(page, supporter_name: "Fan #{i}", message: "Message #{i}", amount_cents: 500 * (i % 4 + 1),
                                    quantity: i % 4 + 1, paid_at: (12 - i).hours.ago)
        end
        create_paid_support(page, supporter_name: "Quiet Quinn", message: "just between us", is_private: true,
                                  amount_cents: 50_000, quantity: 100, paid_at: 30.minutes.ago)
        create_paid_support(page, supporter_name: "Hidden Hal", message: "spam", hidden: true, paid_at: 10.minutes.ago)
      end

      it "pages through the newest first, with the same entries the profile shows" do
        first = wall
        expect(first).to include("sort" => "newest", "page" => 1, "total" => 13, "next_page" => 2)
        expect(first["supporters"].size).to eq(10)
        expect(first["supporters"].first).to include("name" => "Someone", "message" => nil, "reply" => nil)
        expect(first["supporters"].map { |r| r["key"] }).to eq(public_support["recent"].map { |r| r["key"] })

        second = wall(page: 2)
        expect(second).to include("page" => 2, "next_page" => nil)
        expect(second["supporters"].map { |r| r["name"] }).to eq([ "Fan 2", "Fan 1", "Fan 0" ])
        expect((first["supporters"] + second["supporters"]).map { |r| r["key"] }.uniq.size).to eq(13)
      end

      it "puts the biggest support first when sorted by top" do
        top = wall(sort: "top")

        expect(top["sort"]).to eq("top")
        expect(top["supporters"].first).to include("name" => "Someone", "quantity" => 100)
        amounts = top["supporters"].drop(1).map { |r| r["quantity"] }
        expect(amounts).to eq(amounts.sort.reverse)
      end

      it "never shows a hidden entry or a private supporter's words, on any page or sort" do
        bodies = [ wall, wall(page: 2), wall(sort: "top"), wall(sort: "top", page: 2) ].map(&:to_json).join

        [ "Hidden Hal", "spam", "Quiet Quinn", "just between us", "fan@example.com" ].each do |secret|
          expect(bodies).not_to include(secret)
        end
      end

      it "falls back to newest for an unknown sort and keeps the page number in range" do
        expect(wall(sort: "loudest")["sort"]).to eq("newest")
        expect(wall(page: -4)["page"]).to eq(1)
        expect(wall(page: 9_999)).to include("page" => 100, "supporters" => [], "next_page" => nil)
      end

      it "is empty when the creator does not show supporters" do
        page.update!(show_supporters: false)

        expect(wall).to include("supporters" => [], "total" => 0, "next_page" => nil)
      end

      it "is not there for a page that is not taking support" do
        page.update!(enabled: false)
        wall

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "starting a payment" do
    let(:page) { make_creator_ready(user) }

    before do
      enable_support_payments
      stub_checkout_session_create
      page
    end

    def start(params = { quantity: 3 })
      post "/api/v1/profiles/alexrivera/support", params: params, as: :json
    end

    it "needs no account, writes a pending support and returns the Stripe URL" do
      expect { start(quantity: 3, name: "  Dana  ", message: "Great episode!", private: true) }.to change(Support, :count).by(1)

      expect(response).to have_http_status(:created)
      support = Support.last
      expect(json).to eq("url" => "https://checkout.stripe.com/c/pay/#{support.stripe_checkout_session_id}")
      expect(support).to have_attributes(
        status: "pending", amount_cents: 1_500, quantity: 3, currency: "USD", platform_fee_cents: 75,
        supporter_name: "Dana", message: "Great episode!", is_private: true, paid_at: nil,
        user_id: user.id, profile_id: profile.id, support_page_id: page.id
      )
    end

    it "charges on the creator's own Stripe account, with thin.ly's fee as the application fee" do
      start(quantity: 3)

      params = last_checkout[:params]
      support = Support.last
      expect(last_checkout[:options]).to eq(stripe_account: "acct_test_#{user.id}", idempotency_key: "thinly-support-#{support.id}")
      expect(params).to include(mode: "payment")
      expect(params).not_to have_key(:customer)
      expect(params[:line_items]).to eq([ { quantity: 1, price_data: { currency: "usd", unit_amount: 1_500, product_data: { name: "3 coffees for @alexrivera" } } } ])
      expect(params[:payment_intent_data]).to eq(application_fee_amount: 75, metadata: { kind: "support", support_id: support.id.to_s, handle: "alexrivera" })
      expect(params[:metadata]).to include(kind: "support", support_id: support.id.to_s)
      expect(params[:success_url]).to eq("#{SupportPayments.app_host}/@alexrivera?support=success&session_id={CHECKOUT_SESSION_ID}")
      expect(params[:cancel_url]).to eq("#{SupportPayments.app_host}/@alexrivera?support=cancelled")
    end

    it "takes a smaller cut the higher the creator's plan" do
      { "Free" => 75, "Creator" => 45, "Influencer" => 30 }.each do |plan, fee|
        user.plan.update!(name: plan)
        start(quantity: 3)

        expect(Support.last.platform_fee_cents).to eq(fee), plan
        expect(last_checkout[:params][:payment_intent_data][:application_fee_amount]).to eq(fee), plan
      end
    end

    it "sends Stripe no application fee at all on the plan with no fee" do
      user.plan.update!(name: "Business")

      start(quantity: 3)

      expect(Support.last.platform_fee_cents).to eq(0)
      expect(last_checkout[:params][:payment_intent_data]).not_to have_key(:application_fee_amount)
    end

    it "uses the first suggested quantity when none is given" do
      page.update!(suggested_quantities: [ 2, 5 ])

      start({})

      expect(Support.last).to have_attributes(quantity: 2, amount_cents: 1_000)
    end

    it "never lets the page's owner pay on their own card" do
      expect do
        post "/api/v1/profiles/alexrivera/support", params: { quantity: 1 }, headers: auth_headers(user), as: :json
      end.not_to change(Support, :count)

      expect(response).to have_http_status(:forbidden)
      expect(json["error"]).to eq("That's your own page.")
      expect(last_checkout).to be_nil
    end

    describe "amounts" do
      it "takes a custom amount when the creator allows it" do
        start(amount_cents: 1_234)

        expect(Support.last).to have_attributes(amount_cents: 1_234, quantity: 2)
        expect(last_checkout[:params][:line_items].first[:price_data]).to include(unit_amount: 1_234, product_data: { name: "Support for @alexrivera" })
      end

      it "refuses a custom amount when the creator sells whole units only" do
        page.update!(allow_custom_amount: false)

        expect { start(amount_cents: 1_234) }.not_to change(Support, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json["errors"].first).to include("whole coffees")
        expect(Stripe::Checkout::Session).not_to have_received(:create)
      end

      it "refuses amounts outside the limits" do
        [ { amount_cents: 99 }, { amount_cents: 200_001 }, { amount_cents: -500 }, { amount_cents: "lots" } ].each do |params|
          expect { start(params) }.not_to change(Support, :count)
          expect(response).to have_http_status(:unprocessable_content), params.inspect
        end

        page.update!(unit_price_cents: 50_000)
        expect { start(quantity: 5) }.not_to change(Support, :count)
        expect(json["errors"].first).to include("between $1 and $2,000")
      end

      it "refuses a quantity that is not a sensible whole number" do
        [ 0, -1, 101, "three", 1.5 ].each do |quantity|
          expect { start(quantity: quantity) }.not_to change(Support, :count)
          expect(response).to have_http_status(:unprocessable_content), quantity.inspect
        end
      end

      it "never lets the visitor set the price of a unit or the fee" do
        start(quantity: 3, unit_price_cents: 1, platform_fee_cents: 0, currency: "EUR", status: "paid")

        expect(Support.last).to have_attributes(amount_cents: 1_500, platform_fee_cents: 75, currency: "USD", status: "pending")
      end
    end

    describe "attribution" do
      let(:campaign) { launch_campaign(user) }
      let(:channel) { campaign.channels.find_by!(key: "reddit_ads") }
      let(:link) { channel.links.first }
      let!(:click) { Click.create!(link: link, is_bot: false, uid: "AttribClick00001") }

      it "remembers the click, link, channel and campaign that brought the supporter" do
        start(quantity: 1, cid: click.uid, utm: { source: "reddit", medium: "paid_social", campaign: "launch", evil: "x" },
              referrer: "https://www.reddit.com/r/podcasts/")

        expect(Support.last).to have_attributes(
          click_id: click.id, link_id: link.id, link_campaign_id: campaign.id, campaign_channel_id: channel.id,
          utm: { "source" => "reddit", "medium" => "paid_social", "campaign" => "launch" },
          referrer: "https://www.reddit.com/r/podcasts/"
        )
        expect(Support.last.source).to eq(kind: "channel", label: "Reddit Ads · #{campaign.name}")
      end

      it "ignores a click id that belongs to someone else's link" do
        stranger_click = Click.create!(link: create(:link, user: create(:user)), is_bot: false, uid: "StrangerClick002")

        start(quantity: 1, cid: stranger_click.uid)

        expect(response).to have_http_status(:created)
        expect(Support.last).to have_attributes(click_id: nil, link_id: nil, link_campaign_id: nil, campaign_channel_id: nil)
      end

      it "ignores a click id that is not one" do
        start(quantity: 1, cid: "'; DROP TABLE supports;--")

        expect(response).to have_http_status(:created)
        expect(Support.last.click_id).to be_nil
      end
    end

    it "answers 404 for a profile that is not taking support" do
      page.update!(enabled: false)
      expect { start }.not_to change(Support, :count)
      expect(response).to have_http_status(:not_found)

      post "/api/v1/profiles/nobody/support", params: { quantity: 1 }, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "works for a handle with a dot in it" do
      profile.update!(handle: "alex.rivera")

      post "/api/v1/profiles/alex.rivera/support", params: { quantity: 1 }, as: :json

      expect(response).to have_http_status(:created)
      expect(last_checkout[:params][:success_url]).to include("/@alex.rivera?support=success")
    end

    it "marks the attempt failed and charges nothing when Stripe is unavailable" do
      allow(Stripe::Checkout::Session).to receive(:create).and_raise(Stripe::APIConnectionError.new("down"))

      start

      expect(response).to have_http_status(:service_unavailable)
      expect(json["error"]).to include("Nothing was charged")
      expect(Support.last).to have_attributes(status: "failed", stripe_checkout_session_id: nil)
    end
  end

  describe "coming back from Stripe" do
    let(:page) { make_creator_ready(user, thank_you_message: "You made my week.") }
    let(:support) { create_pending_support(page, supporter_name: "Dana") }

    before { enable_support_payments }

    def confirm(session_id = support.stripe_checkout_session_id, handle: "alexrivera")
      get "/api/v1/profiles/#{handle}/support/confirm", params: { session_id: session_id }
    end

    it "asks Stripe, on the creator's account, and marks the support paid" do
      allow(Stripe::Checkout::Session).to receive(:retrieve)
        .with(support.stripe_checkout_session_id, { stripe_account: "acct_test_#{user.id}" })
        .and_return(stripe_session_for(support))

      confirm

      expect(response).to have_http_status(:ok)
      expect(json).to eq(
        "status" => "paid", "thank_you_message" => "You made my week.",
        "support" => { "name" => "Dana", "quantity" => 3, "amount_cents" => 1_500, "currency" => "USD" }
      )
      expect(support.reload).to have_attributes(status: "paid", supporter_email: "fan@example.com")
    end

    it "stays pending when Stripe says the money has not arrived" do
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(stripe_session_for(support, payment_status: "unpaid", status: "open"))

      confirm

      expect(json["status"]).to eq("pending")
      expect(support.reload).to have_attributes(status: "pending", paid_at: nil)
    end

    it "reports an expired checkout as failed" do
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(stripe_session_for(support, payment_status: "unpaid", status: "expired"))

      confirm

      expect(json["status"]).to eq("failed")
      expect(support.reload.status).to eq("failed")
    end

    it "does not take the browser's word for it: a session Stripe reports for another support changes nothing" do
      other = create_pending_support(page)
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(stripe_session_for(other))

      confirm

      expect(json["status"]).to eq("pending")
      expect(support.reload.status).to eq("pending")
      expect(other.reload.status).to eq("pending")
    end

    it "answers 404 for a session that is not this profile's" do
      other_user = create(:user)
      other_page = make_creator_ready(other_user, handle: "someoneelse")
      theirs = create_pending_support(other_page)
      expect(Stripe::Checkout::Session).not_to receive(:retrieve)

      confirm(theirs.stripe_checkout_session_id)
      expect(response).to have_http_status(:not_found)

      confirm("cs_test_made_up")
      expect(response).to have_http_status(:not_found)

      confirm("")
      expect(response).to have_http_status(:not_found)
    end

    it "does not ask Stripe again once the support is settled" do
      support.mark_paid!(stripe_session_for(support))
      expect(Stripe::Checkout::Session).not_to receive(:retrieve)

      confirm

      expect(json["status"]).to eq("paid")
    end

    it "answers pending, not an error, when Stripe cannot be reached" do
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_raise(Stripe::APIConnectionError.new("down"))

      confirm

      expect(response).to have_http_status(:ok)
      expect(json["status"]).to eq("pending")
    end

    it "falls back to a default thank-you" do
      page.update!(thank_you_message: nil)
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(stripe_session_for(support))

      confirm

      expect(json["thank_you_message"]).to include("@alexrivera")
    end
  end

  describe "the Connect webhook" do
    let(:page) { make_creator_ready(user) }
    let(:account_id) { "acct_test_#{user.id}" }
    let(:campaign) { launch_campaign(user) }
    let(:link) { campaign.channels.find_by!(key: "reddit_ads").links.first }
    let(:click) { Click.create!(link: link, is_bot: false, uid: "WebhookClick0001") }
    let(:support) do
      create_pending_support(page, amount_cents: 2_500, click: click, link: link, link_campaign: campaign,
                                   campaign_channel: link.campaign_channel)
    end

    before do
      enable_support_payments
      allow(SupportPayments).to receive(:connect_webhook_secret).and_return(SupportPaymentsHelpers::CONNECT_SECRET)
    end

    it "marks a completed checkout paid and credits the click" do
      post_connect_event("checkout.session.completed", session_payload(support), account: account_id)

      expect(response).to have_http_status(:ok)
      expect(support.reload).to have_attributes(status: "paid", amount_cents: 2_500, supporter_email: "fan@example.com")
      expect(Conversion.find_by(source: "support")).to have_attributes(value_cents: 2_500, link_campaign_id: campaign.id)
      expect(CampaignReport.call(campaign)[:totals]).to include(conversions: 1, conversion_value_cents: 2_500)
    end

    it "counts once when the browser confirmation and the webhook both arrive" do
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(stripe_session_for(support))

      get "/api/v1/profiles/alexrivera/support/confirm", params: { session_id: support.stripe_checkout_session_id }
      first_paid_at = support.reload.paid_at
      post_connect_event("checkout.session.completed", session_payload(support), account: account_id)
      post_connect_event("checkout.session.completed", session_payload(support), account: account_id)

      expect(support.reload).to have_attributes(status: "paid", paid_at: first_paid_at)
      expect(Conversion.where(source: "support").count).to eq(1)
      expect(SupportPayments::Dashboard.new(user, profile).earnings).to include(total_cents: 2_500, supporters_count: 1)
    end

    it "handles a redelivered event only once" do
      allow(SupportPayments::WebhookHandler).to receive(:call).and_call_original

      2.times { post_connect_event("checkout.session.completed", session_payload(support), account: account_id, id: "evt_same") }

      expect(response).to have_http_status(:ok)
      expect(SupportPayments::WebhookHandler).to have_received(:call).once
    end

    it "does not mark paid a checkout that completed without payment yet" do
      post_connect_event("checkout.session.completed", session_payload(support, payment_status: "unpaid"), account: account_id)

      expect(support.reload.status).to eq("pending")

      post_connect_event("checkout.session.async_payment_succeeded", session_payload(support), account: account_id)
      expect(support.reload.status).to eq("paid")
    end

    it "marks an expired checkout failed" do
      post_connect_event("checkout.session.expired", session_payload(support, payment_status: "unpaid", status: "expired"), account: account_id)

      expect(support.reload.status).to eq("failed")
    end

    it "ignores a session from a different connected account, even one carrying our ids" do
      post_connect_event("checkout.session.completed", session_payload(support), account: "acct_someone_else")

      expect(response).to have_http_status(:ok)
      expect(support.reload.status).to eq("pending")
    end

    it "ignores a session whose id is not the one we created" do
      post_connect_event("checkout.session.completed", session_payload(support, id: "cs_test_forged"), account: account_id)

      expect(support.reload.status).to eq("pending")
    end

    it "ignores checkouts that are nothing to do with Support" do
      post_connect_event("checkout.session.completed", session_payload(support, metadata: { kind: "something_else", support_id: support.id.to_s }), account: account_id)

      expect(support.reload.status).to eq("pending")
    end

    it "withdraws the support and its conversion on a full refund" do
      support.mark_paid!(stripe_session_for(support))

      post_connect_event("charge.refunded", { id: "ch_1", object: "charge", amount: 2_500, amount_refunded: 2_500, refunded: true,
                                              currency: "usd", payment_intent: support.stripe_payment_intent_id }, account: account_id)

      expect(support.reload.status).to eq("refunded")
      expect(Conversion.where(source: "support")).to be_empty
      expect(SupportPayments::Dashboard.new(user, profile).earnings).to include(total_cents: 0, supporters_count: 0)
    end

    it "keeps the creator's account flags in step with Stripe" do
      page
      post_connect_event("account.updated", { id: account_id, object: "account", charges_enabled: false, payouts_enabled: false,
                                              details_submitted: true, country: "US", default_currency: "usd" }, account: account_id)

      expect(user.creator_account.reload).to have_attributes(charges_enabled: false, ready?: false)
      get "/api/v1/profiles/alexrivera"
      expect(json["support"]).to be_nil
    end

    it "only applies signed merchant status for the matching connected account" do
      page
      event = { id: account_id, object: "account", charges_enabled: true, details_submitted: true, payouts_enabled: true,
                capabilities: { card_payments: "inactive" }, requirements: { currently_due: [ "business_profile.url" ] } }
      post_connect_event("account.updated", event, account: "acct_other")
      expect(user.creator_account.reload).to be_ready
      post_connect_event("account.updated", event, account: account_id)
      expect(user.creator_account.reload).to have_attributes(charges_enabled: false, details_submitted: false, ready?: false)
      post_connect_event("account.updated", event.merge(capabilities: { card_payments: "active" }, requirements: {}), account: account_id)
      expect(user.creator_account.reload).to be_ready
    end

    it "rejects a payload that Stripe did not sign" do
      post_connect_event("checkout.session.completed", session_payload(support), account: account_id, secret: "whsec_wrong")

      expect(response).to have_http_status(:bad_request)
      expect(support.reload.status).to eq("pending")
      expect(ProcessedStripeEvent.count).to eq(0)
    end

    it "rejects a payload with no signature at all" do
      post "/api/v1/webhooks/connect", params: { id: "evt_1", type: "checkout.session.completed" }.to_json, headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:bad_request)
    end

    it "answers 503 until the signing secret is configured, rather than trusting anything" do
      allow(SupportPayments).to receive(:connect_webhook_secret).and_return(nil)

      post_connect_event("checkout.session.completed", session_payload(support), account: account_id)

      expect(response).to have_http_status(:service_unavailable)
      expect(support.reload.status).to eq("pending")
    end

    it "asks Stripe to redeliver when handling fails, instead of losing the event" do
      allow(SupportPayments::WebhookHandler).to receive(:call).and_raise(ActiveRecord::ConnectionNotEstablished)

      event_id = post_connect_event("checkout.session.completed", session_payload(support), account: account_id)

      expect(response).to have_http_status(:internal_server_error)
      expect(ProcessedStripeEvent.exists?(stripe_event_id: event_id)).to be(false)
    end

    it "leaves the platform's own subscription webhook exactly where it was" do
      expect(Rails.application.routes.recognize_path("/api/v1/webhooks", method: :post)).to include(controller: "api/v1/webhooks", action: "create")
      expect(Rails.application.routes.recognize_path("/api/v1/webhooks/connect", method: :post)).to include(controller: "api/v1/connect_webhooks", action: "create")
    end
  end
end
