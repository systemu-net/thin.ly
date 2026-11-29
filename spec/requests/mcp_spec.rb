require "rails_helper"

RSpec.describe "MCP server", type: :request do
  let!(:user) { create(:user) }
  let(:key) { ApiKey.generate!(user: user, name: "agent") }
  let(:headers) { { "Authorization" => "Bearer #{key.plaintext}", "Accept" => "application/json, text/event-stream" } }

  before do
    stub_link_jobs
    allow(SiteInspector).to receive(:call).and_return("ok" => false)
  end

  def rpc(method, params = nil, id: 1, with: headers)
    post "/mcp", params: { jsonrpc: "2.0", id: id, method: method, params: params }.compact.to_json,
                 headers: with.merge("CONTENT_TYPE" => "application/json")
  end

  def call_tool(name, arguments = {})
    rpc("tools/call", { name: name, arguments: arguments })
    json["result"]
  end

  describe "transport" do
    it "requires an API key and says where to get one" do
      rpc("tools/list", with: {})

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include("Bearer")
      expect(json["error"]["message"]).to include("/developers")
    end

    it "rejects a revoked key" do
      key.revoke!
      rpc("tools/list")
      expect(response).to have_http_status(:unauthorized)
    end

    it "offers no server-to-client stream and has no session to delete" do
      get "/mcp", headers: headers
      expect(response).to have_http_status(:method_not_allowed)
      expect(response.headers["Allow"]).to eq("POST")

      delete "/mcp", headers: headers
      expect(response).to have_http_status(:method_not_allowed)
    end

    it "reports unparseable JSON as a JSON-RPC parse error" do
      post "/mcp", params: "{nope", headers: headers.merge("CONTENT_TYPE" => "application/json")

      expect(response).to have_http_status(:bad_request)
      expect(json["error"]["code"]).to eq(-32_700)
    end

    it "acknowledges notifications without a body" do
      post "/mcp", params: { jsonrpc: "2.0", method: "notifications/initialized" }.to_json, headers: headers.merge("CONTENT_TYPE" => "application/json")

      expect(response).to have_http_status(:accepted)
      expect(response.body).to be_blank
    end

    it "answers a batch" do
      post "/mcp", headers: headers.merge("CONTENT_TYPE" => "application/json"), params: [
        { jsonrpc: "2.0", id: 1, method: "ping" },
        { jsonrpc: "2.0", method: "notifications/initialized" },
        { jsonrpc: "2.0", id: 2, method: "tools/list" }
      ].to_json

      expect(json.map { |r| r["id"] }).to eq([ 1, 2 ])
    end
  end

  describe "protocol" do
    it "negotiates a version the client asked for when it knows it" do
      rpc("initialize", { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "spec", version: "1" } })

      expect(response.media_type).to eq("application/json")
      expect(json["result"]).to include("protocolVersion" => "2025-03-26")
      expect(json["result"]["serverInfo"]).to include("name" => "thinly")
      expect(json["result"]["capabilities"]).to have_key("tools")
      expect(json["result"]["instructions"]).to include("never spends money")
    end

    it "falls back to its newest version for one it does not know" do
      rpc("initialize", { protocolVersion: "1999-01-01" })
      expect(json["result"]["protocolVersion"]).to eq(McpServer::PROTOCOL_VERSIONS.first)
    end

    it "lists tools with a schema each, and no internal fields" do
      rpc("tools/list")

      tools = json["result"]["tools"]
      expect(tools.map { |t| t["name"] }).to include("shorten_url", "plan_campaign", "launch_campaign", "get_campaign_report", "log_spend", "get_support_summary")
      expect(tools).to all(include("description", "inputSchema"))
      expect(tools.flat_map(&:keys)).not_to include("writes")
      expect(tools.find { |t| t["name"] == "plan_campaign" }["annotations"]).to include("readOnlyHint" => true)
    end

    it "offers the Supporters goal only while support payments are on" do
      goal_enums = lambda do
        rpc("tools/list")
        json["result"]["tools"].select { |t| t.dig("inputSchema", "properties", "goal") }
                               .to_h { |t| [ t["name"], t.dig("inputSchema", "properties", "goal", "enum") ] }
      end

      allow(SupportPayments).to receive(:enabled?).and_return(false)
      expect(goal_enums.call.values).to all(eq(CampaignCatalog::GOALS.keys - [ "supporters" ]))

      allow(SupportPayments).to receive(:enabled?).and_return(true)
      expect(goal_enums.call).to include("plan_campaign" => CampaignCatalog::GOALS.keys, "launch_campaign" => CampaignCatalog::GOALS.keys)
    end

    it "answers unknown methods and tools in the protocol's own terms" do
      rpc("resources/subscribe")
      expect(json["error"]["code"]).to eq(-32_601)

      rpc("tools/call", { name: "delete_everything" })
      expect(json["error"]["code"]).to eq(-32_602)
    end
  end

  describe "tools" do
    it "shortens a URL, with attribution and a campaign when asked" do
      campaign = user.link_campaigns.create!(name: "Launch week")

      result = call_tool("shorten_url", url: "levelcode.ai/pricing", title: "Pricing", campaign_id: campaign.id, utm_source: "newsletter")

      link = user.links.last
      expect(result["isError"]).to be(false)
      expect(result["structuredContent"]).to include("short_code" => link.lookup_code, "campaign_id" => campaign.id)
      expect(result["content"].first["text"]).to include(link.lookup_code)
      expect(link.original_url).to include("https://levelcode.ai/pricing?utm_source=newsletter").and include("utm_campaign=launch-week")
    end

    it "reports a tool failure as a result the model can read, not a protocol error" do
      result = call_tool("shorten_url", {})
      expect(result).to include("isError" => true)
      expect(result["content"].first["text"]).to include("Missing required argument")

      result = call_tool("get_campaign_report", campaign_id: 999_999)
      expect(result).to include("isError" => true)
      expect(result["content"].first["text"]).to include("list_campaigns")
    end

    it "plans a campaign without saving anything" do
      result = nil
      expect {
        result = call_tool("plan_campaign", goal: "awareness", budget: 500, destination_url: "https://levelcode.ai", audience: "developers")
      }.not_to change(LinkCampaign, :count)

      plan = result["structuredContent"]
      expect(plan).to include("budget" => 500.0, "reserve" => 50.0)
      expect(plan["channels"].first).to include("key", "budget", "why")
      expect(plan["channels"].sum { |c| c["budget"] } + plan["reserve"]).to eq(500.0)
    end

    it "plans a Supporters campaign for the account's own page, read from its profile" do
      enable_support_payments
      stub_const("ENV", ENV.to_h.merge("DEV_HOST" => "https://thin.ly", "SUPPORT_APP_HOST" => nil, "PROFILE_HOST" => nil))
      user.profile.update!(handle: "maria", display_name: "Maria Lopez")

      result = call_tool("plan_campaign", goal: "supporters", budget: 300, destination_url: "thin.ly/@maria")

      plan = result["structuredContent"]
      expect(result["isError"]).to be(false)
      expect(plan).to include("goal" => "Supporters", "audience" => "Fans & communities")
      expect(plan["name"]).to start_with("Maria Lopez — Supporters")
      expect(plan["forecast"]["conversions"]).to end_with(" supporters")
      expect(SiteInspector).not_to have_received(:call)
    end

    it "launches a campaign and hands back a tracked link per channel" do
      result = call_tool("launch_campaign", goal: "signups", budget: 500, destination_url: "https://levelcode.ai",
                                            audience: "developers", brand_name: "LevelCode", offer: "An AI-native editor")

      data = result["structuredContent"]
      campaign = user.link_campaigns.find(data["campaign_id"])
      expect(campaign).to have_attributes(goal: "signups", budget_cents: 50_000)
      expect(data["channels"].size).to eq(campaign.channels.count)
      expect(data["channels"]).to all(include("tracked_link"))
      expect(data["dashboard_url"]).to end_with("/campaigns/#{campaign.id}")
      expect(result["content"].first["text"]).to include("Nothing has been spent yet")
    end

    it "runs a campaign end to end: launch, go live, log spend, read the verdict" do
      campaign = launch_campaign(user)
      reddit = campaign.channels.find_by!(key: "reddit_ads")
      add_clicks(reddit.links.first, humans: 100, bots: 40)

      expect(call_tool("set_channel_status", campaign_id: campaign.id, channel: "Reddit Ads", status: "live")["isError"]).to be(false)
      spend = call_tool("log_spend", campaign_id: campaign.id, channel: "reddit_ads", amount: 60, note: "week 1")
      expect(spend["structuredContent"]).to include("amount" => 60.0, "channel_total" => 60.0)
      expect(reddit.spends.first).to have_attributes(amount_cents: 6_000, source: "mcp")

      report = call_tool("get_campaign_report", campaign_id: campaign.id)["structuredContent"]
      expect(report["totals"]).to include("visitors" => 100, "bots_filtered" => 40, "spend" => 60.0, "cost_per_visitor" => 0.6)
      expect(report["channels"].find { |c| c["key"] == "reddit_ads" }).to include("verdict" => "Working", "status" => "live")
      expect(report["next_actions"]).not_to be_empty

      listed = call_tool("list_campaigns")["structuredContent"]["campaigns"].find { |c| c["id"] == campaign.id }
      expect(listed).to include("visitors" => 100, "spend" => 60.0, "channels_live" => 1)
    end

    it "reads link statistics by code or by full short URL" do
      link = create(:link, user: user)
      add_clicks(link, humans: 5, bots: 2)

      stats = call_tool("get_link_stats", short_code: "https://thin.ly/#{link.lookup_code}?r=qr")["structuredContent"]

      expect(stats).to include("visitors" => 5, "bots" => 2, "clicks" => 7)
    end

    it "records a conversion, once" do
      campaign = launch_campaign(user)
      click = Click.create!(link: campaign.channels.first.links.first, is_bot: false, uid: "McpClickUid00001")

      first = call_tool("record_conversion", click_id: click.uid, event: "purchase", value: 49, external_id: "o-1")
      again = call_tool("record_conversion", click_id: click.uid, event: "purchase", value: 49, external_id: "o-1")

      expect(first["structuredContent"]).to include("created" => true, "value" => 49.0, "campaign_id" => campaign.id)
      expect(again["structuredContent"]).to include("created" => false)
      expect(Conversion.count).to eq(1)
    end

    it "summarises Support earnings and where they came from" do
      enable_support_payments
      page = make_creator_ready(user, handle: "alexrivera")
      bio = create(:link, user: user, title: "Instagram bio")
      create_paid_support(page, amount_cents: 2_500, link: bio, link_campaign_id: bio.link_campaign_id)
      create_paid_support(page, amount_cents: 500)
      create_pending_support(page, amount_cents: 9_900)

      result = call_tool("get_support_summary")

      expect(result["isError"]).to be(false)
      expect(result["structuredContent"]).to include("live" => true, "currency" => "USD", "platform_fee_percent" => 5.0)
      expect(result["structuredContent"]["earnings"]).to include("total" => 30.0, "last_30_days" => 30.0, "supporters" => 2)
      expect(result["structuredContent"]["sources"].first).to eq("kind" => "link", "label" => "Instagram bio", "amount" => 25.0, "supporters" => 1, "members" => 0)
      expect(result["content"].first["text"]).to include("$30 from 2 supporters").and include("Instagram bio")
    end

    it "says plainly when Support is not live, and works with a read-only key" do
      readonly = ApiKey.generate!(user: user, name: "viewer", access: "read")

      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "get_support_summary", arguments: {} } }.to_json,
                   headers: { "Authorization" => "Bearer #{readonly.plaintext}", "CONTENT_TYPE" => "application/json" }

      expect(json["result"]).to include("isError" => false)
      expect(json["result"]["structuredContent"]).to include("live" => false)
      expect(json["result"]["content"].first["text"]).to include("not live")
    end

    it "cannot see or touch another account's data" do
      theirs = launch_campaign(create(:user))

      expect(call_tool("get_campaign_report", campaign_id: theirs.id)).to include("isError" => true)
      expect(call_tool("log_spend", campaign_id: theirs.id, channel: "reddit_ads", amount: 5)).to include("isError" => true)
      expect(CampaignSpend.count).to eq(0)
    end

    it "keeps a read-only key to reading" do
      # A read-only key is held to GET on the REST API, but every MCP call is a
      # POST — so here the tool layer is what enforces it.
      readonly = ApiKey.generate!(user: create(:user), name: "viewer", access: "read")

      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                   headers: { "Authorization" => "Bearer #{readonly.plaintext}", "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:ok)
      expect(json["result"]["tools"]).not_to be_empty

      post "/mcp", params: { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "shorten_url", arguments: { url: "https://a.example" } } }.to_json,
                   headers: { "Authorization" => "Bearer #{readonly.plaintext}", "CONTENT_TYPE" => "application/json" }

      expect(json["result"]).to include("isError" => true)
      expect(json["result"]["content"].first["text"]).to include("read-only")
      expect(Link.count).to eq(0)
    end
  end
end
