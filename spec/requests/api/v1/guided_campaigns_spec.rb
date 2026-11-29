require "rails_helper"

RSpec.describe "Guided campaigns API", type: :request do
  # Eager: creating a user also creates their default campaign, which would
  # otherwise land inside the `expect { … }.to change` blocks below.
  let!(:user) { create(:user) }
  let(:headers) { auth_headers(user) }
  let(:brief) { CampaignHelpers::BRIEF }
  # Developers + signups at $500: three paid channels and three free ones.
  let(:planned_channels) { 6 }

  before { stub_link_jobs }

  describe "GET /api/v1/campaign_catalog" do
    it "is public and lists what the planner knows" do
      get "/api/v1/campaign_catalog"

      expect(response).to have_http_status(:ok)
      expect(json["goals"].map { |g| g["key"] }).to include("awareness", "signups", "sales")
      expect(json["channels"].map { |c| c["key"] }).to include("reddit_ads", "email")
      expect(json["services"].map { |s| s["key"] }).to include("conversions", "pixels")
    end

    it "offers the browser extension only when there is a listing to install it from" do
      listing = "https://chromewebstore.google.com/detail/thinly/abcdefghijklmnopabcdefghijklmnop"

      stub_const("ENV", ENV.to_h.merge("EXTENSION_STORE_URL" => nil))
      get "/api/v1/campaign_catalog"
      expect(json["features"]).to include("extension_url" => nil)
      expect(response.body).not_to match(/browser extension/i)

      stub_const("ENV", ENV.to_h.merge("EXTENSION_STORE_URL" => " #{listing} "))
      get "/api/v1/campaign_catalog"
      expect(json.dig("features", "extension_url")).to eq(listing)

      # The value becomes an href on a public page.
      [ "javascript:alert(1)", "http://example.com/x", "https://example.com/\"><script>" ].each do |bad|
        stub_const("ENV", ENV.to_h.merge("EXTENSION_STORE_URL" => bad))
        get "/api/v1/campaign_catalog"
        expect(json.dig("features", "extension_url")).to be_nil, bad
      end
    end

    it "says whether posts and memberships are on for every new creator, so the home page promises only those" do
      stub_const("ENV", ENV.to_h.merge("CREATOR_FEATURES" => nil))
      get "/api/v1/campaign_catalog"
      expect(json["features"]).to include("posts" => false, "members" => false)

      stub_const("ENV", ENV.to_h.merge("CREATOR_FEATURES" => "posts, members"))
      get "/api/v1/campaign_catalog"
      expect(json["features"]).to include("posts" => true, "members" => true)
    end
  end

  describe "POST /api/v1/campaign_plans/preview" do
    it "plans for a visitor with no account, saving nothing" do
      expect {
        post "/api/v1/campaign_plans/preview", params: { brief: brief }, as: :json
      }.not_to change(LinkCampaign, :count)

      expect(response).to have_http_status(:ok)
      expect(json["plan"]["budget"]["total_cents"]).to eq(50_000)
      expect(json["plan"]["channels"].first["key"]).to be_present
    end

    it "accepts a bare domain and a budget typed like a human types it" do
      post "/api/v1/campaign_plans/preview", params: { goal: "traffic", budget: "$1,250.50", destination_url: "levelcode.ai" }, as: :json

      expect(response).to have_http_status(:ok)
      expect(json["plan"]["budget"]["total_cents"]).to eq(125_050)
    end

    it "fills the brief from the page when asked to look" do
      allow(SiteInspector).to receive(:call).with("https://acme.dev").and_return(
        "ok" => true, "brand" => "Acme", "audience" => "developers", "goal" => "signups", "description" => "Deploy in one command."
      )

      post "/api/v1/campaign_plans/preview", params: { budget: 300, destination_url: "acme.dev", inspect: true }, as: :json

      expect(json["plan"]).to include("brand_name" => "Acme")
      expect(json["plan"]["goal"]["key"]).to eq("signups")
      expect(json["plan"]["audience"]["key"]).to eq("developers")
      expect(json["site"]["brand"]).to eq("Acme")
    end

    it "explains a brief it cannot plan" do
      post "/api/v1/campaign_plans/preview", params: { goal: "awareness", budget: 100, destination_url: "" }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to include("http")
    end
  end

  describe "POST /api/v1/campaigns/plan" do
    it "requires an account" do
      post "/api/v1/campaigns/plan", params: { brief: brief }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns a plan and the AI allowance, and saves nothing" do
      expect {
        post "/api/v1/campaigns/plan", params: { brief: brief }, headers: headers, as: :json
      }.not_to change(LinkCampaign, :count)

      expect(response).to have_http_status(:ok)
      expect(json["plan"]["channels"].map { |c| c["key"] }).to include("reddit_ads")
      expect(json["ai"]).to include("limit" => 30, "used" => 0, "remaining" => 30)
    end

    it "re-plans around a split the customer edited" do
      post "/api/v1/campaigns/plan", headers: headers, as: :json,
           params: { brief: brief, plan: { channels: [ { key: "reddit_ads", budget_cents: 40_000 } ] } }

      expect(json["plan"]["channels"].map { |c| [ c["key"], c["budget_cents"] ] }).to eq([ [ "reddit_ads", 40_000 ] ])
      expect(json["plan"]["budget"]["reserve_cents"]).to eq(10_000)
    end

    it "refuses a split that spends more than the budget" do
      post "/api/v1/campaigns/plan", headers: headers, as: :json,
           params: { brief: brief, plan: { channels: [ { key: "reddit_ads", budget_cents: 60_000 } ] } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to include("more than the campaign budget")
    end
  end

  describe "POST /api/v1/campaigns/launch" do
    def launch(params = { brief: brief })
      post "/api/v1/campaigns/launch", params: params, headers: headers, as: :json
    end

    it "creates the campaign, a channel per line and a tracked link per channel" do
      expect { launch }.to change(LinkCampaign, :count).by(1)
        .and change(CampaignChannel, :count).by(planned_channels)
        .and change(Link, :count).by(planned_channels)

      expect(response).to have_http_status(:created)
      campaign = LinkCampaign.find(json["campaign"]["id"])
      expect(campaign).to have_attributes(goal: "signups", budget_cents: 50_000, audience: "developers", state: "active", brand_name: "LevelCode")
      expect(campaign.starts_on).to eq(Date.current)
      expect(campaign.kpi_target).to be_positive

      reddit = campaign.channels.find_by!(key: "reddit_ads")
      query = URI.decode_www_form(URI.parse(reddit.links.first.original_url).query).to_h
      expect(query).to include("utm_source" => "reddit", "utm_medium" => "paid_social")
      expect(query["utm_campaign"]).to start_with("levelcode-signups")
      expect(reddit.links.first).to have_attributes(governance_enabled: true, link_campaign_id: campaign.id, variant: "A")
    end

    it "returns the report so the command centre can open immediately" do
      launch

      expect(json["report"]["channels"].size).to eq(planned_channels)
      expect(json["report"]["channels"].first["links"].first["short_url"]).to include(Link.first.lookup_code)
      expect(json["report"]["insights"].first["key"]).to eq("launch_first")
    end

    it "queues the safety scan and QR code for every link, and counts them against the plan" do
      expect { launch }.to change { user.plan.links_created_within_last_30_days }.by(planned_channels)

      expect(LinkScannerJob).to have_received(:perform_async).exactly(planned_channels).times
      expect(QrCodeGeneratorJob).to have_received(:perform_async).exactly(planned_channels).times
    end

    it "still launches when the job queue is down" do
      allow(LinkScannerJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

      expect { launch }.to change(LinkCampaign, :count).by(1)
      expect(response).to have_http_status(:created)
    end

    it "keeps the customer's edited copy but takes structure and money from the planner" do
      launch(brief: brief, plan: {
        summary: "Our own words.",
        channels: [
          { key: "reddit_ads", budget_cents: 20_000, name: "HACKED", kind: "owned", launch_url: "https://evil.example",
            creative: { headlines: [ "  We rebuilt the editor around an agent  ", "" ], source: "edited" } },
          { key: "email", budget_cents: 0 }
        ]
      })

      campaign = LinkCampaign.find(json["campaign"]["id"])
      reddit = campaign.channels.find_by!(key: "reddit_ads")
      expect(reddit).to have_attributes(name: "Reddit Ads", kind: "paid", budget_cents: 20_000, launch_url: "https://ads.reddit.com/")
      expect(reddit.creative).to include("headlines" => [ "We rebuilt the editor around an agent" ], "source" => "edited")
      expect(campaign.channels.pluck(:key)).to eq(%w[reddit_ads email])
      expect(campaign.plan["summary"]).to eq("Our own words.")
    end

    it "stops at the plan's campaign limit and says so" do
      3.times { |i| create(:link_campaign, :guided, user: user, name: "Existing #{i}") }

      expect { launch }.not_to change(LinkCampaign, :count)
      expect(response).to have_http_status(:too_many_requests)
      expect(json).to include("upgrade" => true)
      expect(json["error"]).to include("3 campaigns")
    end

    it "doesn't count link groups toward the limit" do
      4.times { |i| user.link_campaigns.create!(name: "Group #{i}") } # plus the Default group
      2.times { |i| create(:link_campaign, :guided, user: user, name: "Existing #{i}") }

      expect { launch }.to change(LinkCampaign, :count).by(1)
      expect(response).to have_http_status(:created)
    end

    it "stops when the plan cannot cover the links, without creating half a campaign" do
      user.plan.update!(links: 3)

      expect { launch }.not_to change { [ LinkCampaign.count, CampaignChannel.count, Link.count ] }
      expect(response).to have_http_status(:too_many_requests)
      expect(json["error"]).to include("#{planned_channels} tracked links")
    end

    it "rejects a brief with no destination" do
      launch(brief: brief.merge(destination_url: ""))

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  # A creator's goal: supporters on their own thin.ly page.
  describe "a Supporters campaign" do
    let(:supporters_brief) { { goal: "supporters", budget: 300, destination_url: "thin.ly/@maria", days: 14 } }

    before do
      enable_support_payments
      stub_const("ENV", ENV.to_h.merge("DEV_HOST" => "https://thin.ly", "SUPPORT_APP_HOST" => nil, "PROFILE_HOST" => nil))
      user.profile.update!(handle: "maria", display_name: "Maria Lopez", bio: "Hand-thrown ceramics from a tiny studio in Lisbon.")
      allow(SiteInspector).to receive(:call).and_return("ok" => false)
    end

    def launch(params = { brief: supporters_brief })
      post "/api/v1/campaigns/launch", params: params, headers: headers, as: :json
    end

    it "is in the catalog only while support payments are on" do
      get "/api/v1/campaign_catalog"
      expect(json["goals"].first).to include("key" => "supporters", "label" => "Supporters", "destination" => "own_page")

      allow(SupportPayments).to receive(:enabled?).and_return(false)
      get "/api/v1/campaign_catalog"
      expect(json["goals"].map { |g| g["key"] }).not_to include("supporters")
    end

    it "plans from the creator's own page, read from the profile instead of fetched" do
      post "/api/v1/campaigns/plan", params: { brief: supporters_brief, inspect: true }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(SiteInspector).not_to have_received(:call)
      expect(json["site"]).to include("ok" => true, "own_page" => true, "brand" => "Maria Lopez", "audience" => "creators",
                                      "description" => "Hand-thrown ceramics from a tiny studio in Lisbon.", "taking_support" => false)
      expect(json["plan"]).to include("brand_name" => "Maria Lopez")
      expect(json["plan"]["name"]).to start_with("Maria Lopez — Supporters")
      expect(json["plan"]["audience"]).to include("key" => "creators", "inferred" => true)
      expect(json["plan"]["forecast"]).to include("conversion_label" => "supporters")
      expect(json["plan"]["services"].find { |s| s["key"] == "landing" }).to include("state" => "included")
    end

    it "says whether the page can take a payment yet" do
      make_creator_ready(user)
      post "/api/v1/campaigns/plan", params: { brief: supporters_brief, inspect: true }, headers: headers, as: :json

      expect(json["site"]).to include("own_page" => true, "taking_support" => true)
    end

    it "still reads any other page the usual way" do
      post "/api/v1/campaigns/plan", params: { brief: supporters_brief.merge(destination_url: "thin.ly/@someone-else"), inspect: true },
                                     headers: headers, as: :json

      expect(SiteInspector).to have_received(:call).with("https://thin.ly/@someone-else")
    end

    it "launches pointed at the page, with the click id every support is credited by" do
      expect { launch(brief: supporters_brief.merge(track_conversions: false)) }
        .to change { user.plan.campaigns_used(user) }.by(1)

      expect(response).to have_http_status(:created)
      campaign = LinkCampaign.find(json["campaign"]["id"])
      expect(campaign).to have_attributes(goal: "supporters", destination_url: "https://thin.ly/@maria", track_conversions: true,
                                          audience: "creators", brand_name: "Maria Lopez", accent_color: CampaignLauncher::ACCENTS["supporters"])
      expect(campaign.name).to start_with("Maria Lopez — Supporters")
      expect(campaign.links.map(&:original_url)).to all(start_with("https://thin.ly/@maria?").and(include("utm_source=")))
      expect(campaign.links.first.tracks_conversions?).to be(true)
      expect(json["report"]["campaign"]).to include("conversion_label" => "supporters")
      expect(json["report"]["tracking"]).to include("automatic" => true)
      expect(json["campaign"]["goal_label"]).to eq("Supporters")
    end

    it "counts toward the plan's campaigns like any guided campaign" do
      3.times { |i| create(:link_campaign, :guided, user: user, name: "Existing #{i}") }

      expect { launch }.not_to change(LinkCampaign, :count)
      expect(response).to have_http_status(:too_many_requests)
      expect(json["error"]).to include("3 campaigns")
    end

    it "is refused, with the reason, while support payments are off" do
      allow(SupportPayments).to receive(:enabled?).and_return(false)

      expect { launch }.not_to change(LinkCampaign, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to include("support payments")
    end
  end

  describe "a launched campaign" do
    let!(:campaign) { launch_campaign(user) }
    let(:reddit) { campaign.channels.find_by!(key: "reddit_ads") }

    it "appears in the list with its card figures" do
      add_clicks(reddit.links.first, humans: 3, bots: 2)

      get "/api/v1/campaigns", headers: headers

      listed = json["campaigns"].find { |c| c["id"] == campaign.id }
      expect(listed).to include("guided" => true, "goal" => "signups", "budget_cents" => 50_000)
      expect(listed["card"]).to include("visitors" => 3, "channels_total" => planned_channels, "channels_live" => 0)
      expect(json["campaigns"].find { |c| c["default"] }).to include("guided" => false)
    end

    it "serves its report" do
      get "/api/v1/campaigns/#{campaign.id}/report", headers: headers

      expect(response).to have_http_status(:ok)
      expect(json["campaign"]).to include("name" => campaign.name, "days" => 14, "guided" => true)
      expect(json["tracking"]["snippet"]).to include("/t.js")
      expect(json["plan"]["kpis"]).not_to be_empty
    end

    it "hides other people's campaigns" do
      get "/api/v1/campaigns/#{campaign.id}/report", headers: auth_headers(create(:user))
      expect(response).to have_http_status(:not_found)
    end

    describe "channels" do
      it "marks a channel live and stamps the launch" do
        patch "/api/v1/campaigns/#{campaign.id}/channels/#{reddit.id}", params: { status: "live" }, headers: headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(reddit.reload).to have_attributes(status: "live")
        expect(reddit.launched_at).to be_within(5.seconds).of(Time.current)
        expect(json["report"]["pacing"]["status"]).not_to eq("not_started")
      end

      it "ticks launch-kit steps" do
        patch "/api/v1/campaigns/#{campaign.id}/channels/#{reddit.id}", params: { checklist_done: %w[step_1 step_3] }, headers: headers, as: :json

        expect(reddit.reload.checklist.map { |s| s["done"] }).to eq([ true, false, true, false, false ])
      end

      it "moves budget into the reserve but never past the campaign total" do
        reserve = campaign.budget_cents - campaign.channels.sum(:budget_cents)
        ceiling = reddit.budget_cents + reserve
        expect(reserve).to be_positive

        patch "/api/v1/campaigns/#{campaign.id}/channels/#{reddit.id}", params: { budget: (ceiling / 100.0).to_s }, headers: headers, as: :json
        expect(reddit.reload.budget_cents).to eq(ceiling)

        patch "/api/v1/campaigns/#{campaign.id}/channels/#{reddit.id}", params: { budget_cents: ceiling + 100 }, headers: headers, as: :json
        expect(response).to have_http_status(:unprocessable_content)
        expect(json["error"]).to include("over the campaign budget")
        expect(reddit.reload.budget_cents).to eq(ceiling)
      end

      it "saves edited copy" do
        patch "/api/v1/campaigns/#{campaign.id}/channels/#{reddit.id}", headers: headers, as: :json,
              params: { creative: { headlines: [ "Show HN: an editor that reviews its own diffs" ] } }

        expect(reddit.reload.creative).to include("headlines" => [ "Show HN: an editor that reviews its own diffs" ], "source" => "edited")
      end

      it "adds a second tracked link to compare two ads" do
        expect {
          post "/api/v1/campaigns/#{campaign.id}/channels/#{reddit.id}/links", params: { variant: "Video ad" }, headers: headers, as: :json
        }.to change { reddit.links.count }.by(1)

        link = reddit.links.order(:id).last
        expect(link.variant).to eq("Video ad")
        expect(link.original_url).to include("utm_content=video-ad")
      end

      it "adds a catalog channel after launch" do
        post "/api/v1/campaigns/#{campaign.id}/channels", params: { key: "linkedin_ads", budget_cents: 5_000 }, headers: headers, as: :json

        expect(response).to have_http_status(:created)
        channel = campaign.channels.find_by!(key: "linkedin_ads")
        expect(channel).to have_attributes(kind: "paid", budget_cents: 5_000, utm_source: "linkedin")
        expect(channel.links.count).to eq(1)
      end

      it "adds a placement of the customer's own" do
        post "/api/v1/campaigns/#{campaign.id}/channels", params: { name: "Conference booth" }, headers: headers, as: :json

        channel = campaign.channels.order(:id).last
        expect(channel).to have_attributes(key: "custom_conference_booth", kind: "owned", utm_source: "conference_booth")
        expect(channel.links.first.original_url).to include("utm_source=conference_booth")
      end

      it "removes a channel but leaves its link working" do
        link = reddit.links.first

        delete "/api/v1/campaigns/#{campaign.id}/channels/#{reddit.id}", headers: headers

        expect(response).to have_http_status(:ok)
        expect(link.reload).to have_attributes(campaign_channel_id: nil, link_campaign_id: campaign.id, state: "active")
      end
    end

    describe "the spend ledger" do
      it "logs what was paid and turns the estimate into a fact" do
        post "/api/v1/campaigns/#{campaign.id}/spends", headers: headers, as: :json,
             params: { channel_id: reddit.id, amount: "84.50", spent_on: "2026-11-20", note: "Days 1–3" }

        expect(response).to have_http_status(:created)
        expect(reddit.spends.first).to have_attributes(amount_cents: 8_450, spent_on: Date.new(2026, 11, 20), source: "manual")
        expect(json["report"]["channels"].find { |c| c["key"] == "reddit_ads" }).to include("spend_cents" => 8_450, "spend_source" => "logged")
      end

      it "accepts the running total an ad dashboard shows and records only the difference" do
        reddit.spends.create!(link_campaign: campaign, amount_cents: 3_000, spent_on: Date.current)

        post "/api/v1/campaigns/#{campaign.id}/spends", params: { channel_id: reddit.id, amount: 50, mode: "total" }, headers: headers, as: :json

        expect(reddit.spends.sum(:amount_cents)).to eq(5_000)
        expect(reddit.spends.order(:id).last.amount_cents).to eq(2_000)
      end

      it "rejects nonsense" do
        post "/api/v1/campaigns/#{campaign.id}/spends", params: { channel_id: reddit.id, amount: 0 }, headers: headers, as: :json
        expect(response).to have_http_status(:unprocessable_content)

        post "/api/v1/campaigns/#{campaign.id}/spends", params: { channel_id: 0, amount: 10 }, headers: headers, as: :json
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "deletes an entry" do
        spend = reddit.spends.create!(link_campaign: campaign, amount_cents: 3_000, spent_on: Date.current)

        delete "/api/v1/campaigns/#{campaign.id}/spends/#{spend.id}", headers: headers

        expect(response).to have_http_status(:ok)
        expect(CampaignSpend.exists?(spend.id)).to be(false)
      end
    end

    describe "pixels" do
      it "attaches only the customer's own pixels, and replaces the set" do
        mine = user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")
        theirs = create(:user).tracking_pixels.create!(provider: "meta", pixel_id: "6543210987654321")

        put "/api/v1/campaigns/#{campaign.id}/pixels", params: { pixel_ids: [ mine.id, theirs.id ] }, headers: headers, as: :json
        expect(json["pixel_ids"]).to eq([ mine.id ])

        put "/api/v1/campaigns/#{campaign.id}/pixels", params: { pixel_ids: [] }, headers: headers, as: :json
        expect(campaign.pixel_attachments.count).to eq(0)
      end
    end
  end

  describe "the AI copilot" do
    it "says plainly when it is not configured" do
      allow(CampaignCopilot).to receive(:configured?).and_return(false)

      post "/api/v1/campaigns/copy", params: { brief: brief }, headers: headers, as: :json

      expect(response).to have_http_status(:service_unavailable)
      expect(json["ai"]["available"]).to be(false)
    end

    it "stops at the plan's monthly allowance" do
      allow(CampaignCopilot).to receive(:configured?).and_return(true)
      PlanEntitlements.limit(user, :ai_runs).times { CopilotRun.create!(user: user, kind: "plan") }

      post "/api/v1/campaigns/copy", params: { brief: brief }, headers: headers, as: :json

      expect(response).to have_http_status(:too_many_requests)
      expect(json).to include("upgrade" => true)
    end

    it "returns the plan with the copilot's words merged in" do
      allow(CampaignCopilot).to receive(:configured?).and_return(true)
      copilot = instance_double(CampaignCopilot)
      allow(CampaignCopilot).to receive(:new).with(user: user).and_return(copilot)
      allow(copilot).to receive(:enhance) { |plan, **| plan.merge("generated_by" => "ai", "summary" => "Sharper.") }

      post "/api/v1/campaigns/copy", params: { brief: brief }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(json["plan"]).to include("generated_by" => "ai", "summary" => "Sharper.")
    end

    it "falls back cleanly when the model is unavailable" do
      allow(CampaignCopilot).to receive(:configured?).and_return(true)
      allow_any_instance_of(CampaignCopilot).to receive(:enhance).and_raise(CampaignCopilot::Unavailable, "The AI copilot is busy right now.")

      post "/api/v1/campaigns/copy", params: { brief: brief }, headers: headers, as: :json

      expect(response).to have_http_status(:service_unavailable)
      expect(json["error"]).to include("busy")
    end
  end

  describe "filing a link under a campaign" do
    let(:campaign) { launch_campaign(user) }
    let(:stranger) { create(:user) }

    it "works for the owner" do
      post "/api/v1/links", params: { link: { original_url: "https://example.org/a", link_campaign_id: campaign.id } },
        headers: headers, as: :json

      expect(response).to have_http_status(:created)
      expect(Link.find_by(lookup_code: json.dig("link", "lookup_code")).link_campaign_id).to eq(campaign.id)
    end

    it "never files a new link under another account's campaign — it goes to the caller's own Default" do
      campaign
      post "/api/v1/links", params: { link: { original_url: "https://example.org/a", link_campaign_id: campaign.id } },
        headers: auth_headers(stranger), as: :json

      expect(response).to have_http_status(:created)
      expect(json.dig("link", "link_campaign_id")).to eq(stranger.link_campaigns.find_by(default: true).id)
      expect(campaign.links.reload.pluck(:user_id).uniq).to eq([ user.id ])
    end

    it "refuses another account's campaign on update" do
      own = Link.create!(user: stranger, original_url: "https://example.org/b")

      patch "/api/v1/links/#{own.lookup_code}", params: { link: { link_campaign_id: campaign.id } },
        headers: auth_headers(stranger), as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["errors"].join).to include("was not found on this account")
      expect(own.reload.link_campaign_id).not_to eq(campaign.id)
    end
  end

  describe "classic campaigns" do
    it "still creates a plain group of links" do
      post "/api/v1/campaigns", params: { campaign: { name: "Newsletter", accent_color: "#2a7a5c" } }, headers: headers, as: :json

      expect(response).to have_http_status(:created)
      expect(json).to include("name" => "Newsletter", "guided" => false)
      expect(json).not_to have_key("budget_cents")
    end
  end
end
