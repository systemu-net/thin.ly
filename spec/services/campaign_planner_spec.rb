require "rails_helper"

RSpec.describe CampaignPlanner do
  def plan(**overrides)
    described_class.new(**{
      goal: "awareness", budget_cents: 50_000, destination_url: "https://levelcode.ai",
      audience: "developers", brand_name: "LevelCode", offer: "An AI-native code editor for macOS"
    }.merge(overrides)).call
  end

  def paid(plan) = plan["channels"].select { |c| c["kind"] == "paid" }

  describe "allocation" do
    it "accounts for every cent: channels plus reserve equal the budget" do
      [ 6_000, 12_000, 50_000, 150_000, 800_000 ].each do |budget|
        %w[developers b2b consumers ecommerce local creators].each do |audience|
          result = plan(budget_cents: budget, audience: audience, goal: "leads")
          expect(paid(result).sum { |c| c["budget_cents"] } + result["budget"]["reserve_cents"]).to eq(budget),
            "#{budget} / #{audience} does not add up"
        end
      end
    end

    it "concentrates a small budget instead of spreading it" do
      expect(paid(plan(budget_cents: 8_000)).size).to eq(1)
      expect(paid(plan(budget_cents: 50_000)).size).to eq(3)
    end

    it "never gives a channel less than its learning floor" do
      [ 15_000, 30_000, 50_000, 100_000 ].each do |budget|
        paid(plan(budget_cents: budget, audience: "b2b", goal: "leads")).each do |channel|
          expect(channel["budget_cents"]).to be >= CampaignCatalog.channel(channel["key"])[:floor]
        end
      end
    end

    it "recommends keeping the money when the budget is too small for paid ads to teach anything" do
      result = plan(budget_cents: 2_000)

      expect(paid(result)).to be_empty
      expect(result["summary"]).to include("keep it")
      expect(result["channels"]).not_to be_empty
    end

    it "holds a reserve back once the budget is large enough to split" do
      expect(plan(budget_cents: 50_000)["budget"]["reserve_cents"]).to eq(5_000)
      expect(plan(budget_cents: 10_000)["budget"]["reserve_cents"]).to eq(0)
    end

    it "matches channels to the audience" do
      expect(paid(plan(audience: "developers")).map { |c| c["key"] }).to include("reddit_ads")
      expect(paid(plan(audience: "b2b", goal: "leads")).first["key"]).to eq("linkedin_ads")
      expect(paid(plan(audience: "consumers")).first["key"]).to eq("meta_ads")
      expect(paid(plan(audience: "developers")).map { |c| c["key"] }).not_to include("tiktok_ads")
    end

    it "uses exactly the split the customer chose when one is given" do
      result = plan(channel_budgets: { "reddit_ads" => 30_000, "email" => 0, "not_a_channel" => 999 })

      expect(result["channels"].map { |c| [ c["key"], c["budget_cents"] ] }).to eq([ [ "reddit_ads", 30_000 ], [ "email", 0 ] ])
      expect(result["budget"]["reserve_cents"]).to eq(20_000)
    end
  end

  describe "forecast" do
    it "derives visitors from the budget and the planning cost range" do
      channel = paid(plan).find { |c| c["key"] == "reddit_ads" }
      low, high = CampaignCatalog.channel("reddit_ads")[:cpc]

      expect(channel["forecast"]["clicks_low"]).to eq(channel["budget_cents"] / high)
      expect(channel["forecast"]["clicks_high"]).to eq(channel["budget_cents"] / low)
    end

    it "sets a visitor target inside the forecast range" do
      result = plan
      target = result["kpis"].find { |k| k["key"] == "visitors" }["target"]

      expect(target).to be_between(result["forecast"]["clicks_low"], result["forecast"]["clicks_high"])
    end

    it "forecasts conversions only for goals that have one" do
      expect(plan(goal: "awareness")["forecast"]).not_to have_key("conversions_high")
      expect(plan(goal: "signups")["forecast"]["conversion_label"]).to eq("signups")
      expect(plan(goal: "signups")["kpis"].map { |k| k["key"] }).to include("conversions")
    end
  end

  describe "launch kit" do
    it "gives every channel tracked-link attribution, copy and steps" do
      plan["channels"].each do |channel|
        expect(channel["utm"]).to include("source", "medium", "campaign")
        expect(channel["checklist"]).not_to be_empty
        expect(channel["creative"]["cta"]).to be_present
      end
    end

    it "keeps template copy inside each platform's limits" do
      long_offer = "The fastest way for busy engineering teams to review, test and ship production code without waiting on anyone else"
      plan(offer: long_offer, budget_cents: 800_000, audience: "b2b", goal: "leads")["channels"].each do |channel|
        limits = channel["creative"]["limits"]
        channel["creative"]["headlines"].each { |h| expect(h.length).to be <= limits["headline"] } if limits["headline"]&.positive?
        channel["creative"]["bodies"].each { |b| expect(b.length).to be <= limits["body"] } if limits["body"]&.positive?
      end
    end

    it "writes no headline for platforms that have none, and no body where there is none" do
      channels = plan(audience: "consumers", budget_cents: 800_000)["channels"].index_by { |c| c["key"] }

      expect(channels["tiktok_ads"]["creative"]["headlines"]).to eq([])
      expect(plan["channels"].find { |c| c["key"] == "reddit_ads" }["creative"]["bodies"]).to eq([])
    end

    it "spells out the daily budget in the steps" do
      channel = paid(plan(days: 10)).first
      daily = channel["budget_cents"] / 10 / 100.0

      expect(channel["daily_budget_cents"]).to eq((channel["budget_cents"] / 10.0).round)
      expect(channel["checklist"].map { |s| s["detail"] }.join).to include(format("%g", daily).split(".").first)
    end
  end

  describe "schedule" do
    it "defaults to two weeks starting today and clamps silly lengths" do
      expect(plan["schedule"]).to include("starts_on" => Date.current.iso8601, "days" => 14)
      expect(plan(days: 1)["schedule"]["days"]).to eq(3)
      expect(plan(days: 400)["schedule"]["days"]).to eq(90)
    end

    it "never schedules a start in the past" do
      expect(plan(starts_on: 10.days.ago.to_date)["schedule"]["starts_on"]).to eq(Date.current.iso8601)
    end

    it "always ends the timeline with the wrap-up, even for a three-day campaign" do
      timeline = plan(days: 3)["timeline"]

      expect(timeline.first["title"]).to eq("Launch")
      expect(timeline.last["title"]).to eq("Wrap-up")
      expect(timeline.map { |t| t["date"] }).to eq(timeline.map { |t| t["date"] }.uniq)
    end
  end

  describe "the brief" do
    it "falls back to what the page said when the customer left it blank" do
      result = described_class.new(
        goal: "signups", budget_cents: 30_000, destination_url: "https://www.acme.dev/start",
        site: { "brand" => "Acme", "audience" => "developers", "description" => "Deploy in one command." }
      ).call

      expect(result["brand_name"]).to eq("Acme")
      expect(result["audience"]).to include("key" => "developers", "inferred" => true)
      expect(result["channels"].first["creative"]["headlines"].join).to include("Deploy in one command")
    end

    it "uses the domain as the brand when nothing else is known" do
      expect(described_class.new(goal: "traffic", budget_cents: 0, destination_url: "https://www.acme.dev").brand_name).to eq("Acme")
    end

    it "rejects a brief it cannot plan" do
      expect { plan(goal: "world_domination") }.to raise_error(described_class::InvalidBrief, /Pick a goal/)
      expect { plan(destination_url: "not a url") }.to raise_error(described_class::InvalidBrief, /http/)
      expect { plan(destination_url: "javascript:alert(1)") }.to raise_error(described_class::InvalidBrief)
      expect { plan(budget_cents: -1) }.to raise_error(described_class::InvalidBrief)
    end
  end

  it "is honest about what the numbers are" do
    expect(plan["assumptions"].join).to include("planning ranges").and include("never touches your ad accounts")
  end

  # A creator's goal: people who support them or become a member on their
  # thin.ly page.
  describe "the Supporters goal" do
    let(:page_url) { "https://thin.ly/@maria" }

    before do
      enable_support_payments
      stub_const("ENV", ENV.to_h.merge("DEV_HOST" => "https://thin.ly", "SUPPORT_APP_HOST" => nil, "PROFILE_HOST" => nil))
    end

    def supporters_plan(**overrides)
      described_class.new(**{
        goal: "supporters", budget_cents: 50_000, destination_url: page_url,
        brand_name: "Maria Lopez", offer: "Hand-thrown ceramics from a tiny studio in Lisbon"
      }.merge(overrides)).call
    end

    def service(plan, key) = plan["services"].find { |s| s["key"] == key }

    it "forecasts supporters from an estimated rate, and says it is an estimate" do
      result = supporters_plan
      forecast = result["forecast"]

      expect(result["goal"]).to include("key" => "supporters", "label" => "Supporters", "conversion_label" => "supporters")
      expect(forecast).to include("conversion_label" => "supporters", "conversion_rate_low" => 0.005, "conversion_rate_high" => 0.02)
      expect(forecast["conversions_low"]).to eq((forecast["clicks_low"] * 0.005).floor)
      expect(forecast["conversions_high"]).to eq((forecast["clicks_high"] * 0.02).floor)
      expect(result["assumptions"].join(" ")).to include("Expected supporters are an estimate, not a promise")
        .and include("0.5–2% of visitors support you or become a member")
      expect(result["assumptions"].join(" ")).not_to include("Install conversion tracking")

      kpi = result["kpis"].find { |k| k["key"] == "conversions" }
      expect(kpi).to include("label" => "Supporters")
      expect(kpi["target"]).to be_positive
      expect(kpi["detail"]).to include("counted automatically")
    end

    it "switches the thin.ly page and supporter counting on, with nothing to install" do
      result = supporters_plan

      expect(service(result, "landing")).to include("name" => "Your thin.ly page", "state" => "included")
      expect(service(result, "landing")["summary"]).to start_with("People land on your thin.ly page")
      expect(service(result, "conversions")).to include("name" => "Supporter tracking", "state" => "included")
      expect(service(result, "conversions")["summary"]).to include("support and membership").and include("nothing to install")
      expect(plan["services"].find { |s| s["key"] == "conversions" }["name"]).to eq("Conversion tracking")
    end

    it "needs the snippet like any other goal when it sends people somewhere else" do
      result = supporters_plan(destination_url: "https://maria-ceramics.example/shop")

      expect(service(result, "landing")).to include("state" => "optional", "summary" => CampaignCatalog::SERVICES.find { |s| s[:key] == "landing" }[:summary])
      expect(service(result, "conversions")).to include("name" => "Supporter tracking", "state" => "setup")
      expect(service(result, "conversions")["summary"]).to include("One snippet")
      expect(result["assumptions"].join(" ")).to include("Report supports from your page")
    end

    it "reaches fans and communities unless told otherwise, and asks them to back the work" do
      result = supporters_plan

      expect(result["audience"]).to include("key" => "creators", "inferred" => false)
      expect(paid(result).map { |c| c["key"] }).not_to include("linkedin_ads", "google_search")
      expect(result["channels"].map { |c| c["key"] }).to include("email")
      copy = result["channels"].flat_map { |c| c["creative"]["headlines"] + c["creative"]["bodies"] }.join(" ")
      expect(copy).to include("Support Maria Lopez").and include("If you enjoy it, you can support it.")
      expect(copy).not_to include("See how it works")
      expect(supporters_plan(audience: "developers")["audience"]["key"]).to eq("developers")
    end

    it "is offered only while support payments are switched on" do
      allow(SupportPayments).to receive(:enabled?).and_return(false)

      expect { supporters_plan }.to raise_error(described_class::InvalidBrief, /support payments.*Pick a goal: awareness/)
      expect(CampaignCatalog.available_goal_keys).not_to include("supporters")
      expect(CampaignCatalog.as_json[:goals].map { |g| g[:key] }).not_to include("supporters")
      # A campaign launched while it was on keeps its labels.
      expect(CampaignCatalog.goal("supporters")[:conversion_label]).to eq("supporters")
    end
  end

  it "has template copy and an accent colour for every goal" do
    enable_support_payments

    CampaignCatalog::GOALS.each_key do |goal|
      expect { plan(goal: goal) }.not_to raise_error, goal
      expect(CampaignLauncher::ACCENTS).to have_key(goal)
    end
  end
end
