require "rails_helper"

RSpec.describe CampaignCopilot do
  # Stands in for Anthropic::Client: records the request it was given and
  # returns a canned message, so no spec ever reaches the network.
  class FakeAnthropic
    Block = Struct.new(:type, :text)
    Usage = Struct.new(:input_tokens, :output_tokens)
    Message = Struct.new(:stop_reason, :content, :model, :usage)

    attr_reader :request

    def initialize(payload = nil, stop_reason: :end_turn, error: nil)
      @payload = payload
      @stop_reason = stop_reason
      @error = error
    end

    def beta = self
    def messages = self

    def create(**request)
      @request = request
      raise @error if @error

      text = @payload.is_a?(String) ? @payload : @payload.to_json
      Message.new(@stop_reason, [ Block.new(:thinking, nil), Block.new(:text, text) ], "claude-opus-5-5", Usage.new(1200, 800))
    end
  end

  let(:user) { create(:user) }
  let(:brief) { { goal: "signups", destination_url: "https://levelcode.ai", offer: "An AI-native code editor" } }
  let(:plan) do
    CampaignPlanner.new(goal: "signups", budget_cents: 50_000, destination_url: "https://levelcode.ai",
                        audience: "developers", brand_name: "LevelCode", offer: "An AI-native code editor").call
  end
  let(:reply) do
    {
      summary: "Concentrate on communities where developers already argue about editors.",
      audience_insight: "Developers distrust adverts and reward specifics.",
      watch_outs: [ "Reddit comments can turn hostile; reply within the hour." ],
      channels: [
        { key: "reddit_ads", why: "Editor debates happen daily in these communities.", targeting: [ "r/neovim", "r/vscode" ],
          headlines: [ "We built an editor that reviews its own diffs", "x" * 301 ], bodies: [ "Ignored: Reddit link ads have no body." ], cta: "Try it" },
        { key: "google_search", why: "Captures existing demand.", targeting: [ "ai code editor" ],
          headlines: [ "AI Code Editor for macOS", "This headline is far too long for a search ad" ], bodies: [ "Open source. Bring your own key." ], cta: "Download" },
        { key: "made_up_channel", why: "n/a", targeting: [], headlines: [ "nope" ], bodies: [], cta: "x" }
      ]
    }
  end

  def copilot(client) = described_class.new(user: user, client: client)

  describe "#enhance" do
    let(:client) { FakeAnthropic.new(reply) }
    let(:result) { copilot(client).enhance(plan, brief: brief, site: { "title" => "LevelCode" }) }

    it "asks for structured output with a refusal fallback, on Sonnet for a Free account" do
      result
      request = client.request

      expect(request[:model]).to eq(:"claude-sonnet-5-5")
      expect(request[:betas]).to eq([ "server-side-fallback-2026-07-01" ])
      expect(request[:fallbacks]).to eq(:default)
      expect(request[:output_config][:format]).to include(type: :json_schema)
      expect(request[:output_config][:format][:schema][:required]).to include("channels", "summary")
      expect(request[:system_]).to include("Never invent prices")
      expect(request).not_to have_key(:thinking)
      expect(request).not_to have_key(:tool_choice)
      expect(request[:messages].first[:content]).to include("reddit_ads").and include("headline_limit")
    end

    it "writes on Opus for a paying customer, with the same fallback" do
      paid_client = FakeAnthropic.new(reply)
      described_class.new(user: paying_customer(plan: "creator"), client: paid_client).enhance(plan, brief: brief)

      expect(paid_client.request).to include(model: :"claude-opus-5-5", fallbacks: :default, betas: [ "server-side-fallback-2026-07-01" ])
    end

    it "merges the words and labels the plan as AI-written" do
      reddit = result["channels"].find { |c| c["key"] == "reddit_ads" }

      expect(result).to include("generated_by" => "ai", "summary" => reply[:summary])
      expect(result["watch_outs"]).to eq(reply[:watch_outs])
      expect(result["audience"]["insight"]).to eq(reply[:audience_insight])
      expect(reddit).to include("why" => "Editor debates happen daily in these communities.", "targeting" => [ "r/neovim", "r/vscode" ])
      expect(reddit["creative"]).to include("source" => "ai", "cta" => "Try it")
    end

    it "drops copy that breaks a platform limit instead of truncating it" do
      reddit = result["channels"].find { |c| c["key"] == "reddit_ads" }

      expect(reddit["creative"]["headlines"]).to eq([ "We built an editor that reviews its own diffs" ])
      expect(reddit["creative"]["bodies"]).to eq([])
    end

    it "never lets the model move money or invent channels" do
      expect(result["channels"].map { |c| [ c["key"], c["budget_cents"], c["forecast"] ] })
        .to eq(plan["channels"].map { |c| [ c["key"], c["budget_cents"], c["forecast"] ] })
      expect(result["budget"]).to eq(plan["budget"])
      expect(result["kpis"]).to eq(plan["kpis"])
    end

    it "keeps the template for channels the model skipped" do
      x = result["channels"].find { |c| c["key"] == "x_ads" }

      expect(x["creative"]).to eq(plan["channels"].find { |c| c["key"] == "x_ads" }["creative"])
    end

    it "records the run against the customer's monthly allowance" do
      expect { result }.to change { user.copilot_runs.this_month.count }.by(1)
      expect(user.copilot_runs.last).to have_attributes(kind: "plan", model: "claude-opus-5-5", input_tokens: 1200, output_tokens: 800)
    end

    it "does not mutate the plan it was given" do
      original = plan.deep_dup
      result
      expect(plan).to eq(original)
    end
  end

  describe "when the model cannot help" do
    it "treats a refusal as unavailable and charges nothing" do
      client = FakeAnthropic.new(reply, stop_reason: :refusal)

      expect { copilot(client).enhance(plan, brief: brief) }.to raise_error(described_class::Unavailable, /declined/)
      expect(user.copilot_runs.count).to eq(0)
    end

    it "treats a truncated or unreadable answer as unavailable" do
      expect { copilot(FakeAnthropic.new(reply, stop_reason: :max_tokens)).enhance(plan) }.to raise_error(described_class::Unavailable)
      expect { copilot(FakeAnthropic.new("not json")).enhance(plan) }.to raise_error(described_class::Unavailable, /could not read/)
    end

    it "turns API failures into a message a customer can act on" do
      error = Anthropic::Errors::APIConnectionError.new(url: URI("https://api.anthropic.com"), message: "boom")

      expect { copilot(FakeAnthropic.new(error: error)).enhance(plan) }.to raise_error(described_class::Unavailable, /could not reach/)
    end

    it "is simply off when no key is configured" do
      allow(described_class).to receive(:api_key).and_return(nil)

      expect(described_class.configured?).to be(false)
      expect { described_class.new(user: user).enhance(plan) }.to raise_error(described_class::Unavailable, /not configured/)
    end
  end

  describe "#debrief" do
    it "sends the live numbers and returns a short structured read" do
      campaign = launch_campaign(user)
      client = FakeAnthropic.new({ headline: "Too early to judge.", what_happened: [ "Nothing is live yet." ], do_next: [ "Launch Reddit Ads." ] })

      result = copilot(client).debrief(CampaignReport.call(campaign), campaign: campaign)

      expect(result).to include("headline" => "Too early to judge.", "do_next" => [ "Launch Reddit Ads." ])
      expect(client.request[:messages].first[:content]).to include("All money is in cents").and include("Reddit Ads")
      expect(client.request[:messages].first[:content]).not_to include("checklist")
      expect(user.copilot_runs.last).to have_attributes(kind: "debrief", link_campaign_id: campaign.id)
    end
  end
end
