require "rails_helper"

# The path that makes thin.ly Support different from every other tip jar: a
# short link pointing at a creator's page hands the page a click id, the
# supporter pays, and the money lands on that link in the creator's reports.
RSpec.describe "Support attribution through short links", type: :request do
  let!(:user) { create(:user) }
  let(:browser) { { "User-Agent" => CampaignHelpers::BROWSER_UA } }
  let(:bot) { { "User-Agent" => CampaignHelpers::BOT_UA } }

  before do
    stub_const("ENV", ENV.to_h.merge("DEV_HOST" => "https://thin.ly", "SUPPORT_APP_HOST" => nil, "PROFILE_HOST" => nil))
    user.profile.update!(handle: "alexrivera")
  end

  def location_params
    URI.decode_www_form(URI.parse(response.headers["Location"]).query.to_s).to_h
  end

  describe "which links get a click id" do
    let(:bio_link) { create(:link, user: user, original_url: "https://thin.ly/@alexrivera", title: "Instagram bio") }

    context "with Support switched on" do
      before { enable_support_payments }

      it "gives one to a plain short link that points at a thin.ly profile" do
        get "/#{bio_link.lookup_code}", headers: browser

        expect(response).to have_http_status(:found)
        expect(response.headers["Location"]).to start_with("https://thin.ly/@alexrivera?")
        expect(location_params["tly_cid"]).to eq(bio_link.clicks.last.uid)
      end

      it "recognises the profile URL however it was typed" do
        [ "https://www.thin.ly/@alexrivera", "http://thin.ly/@alexrivera?ref=ig", "HTTPS://Thin.ly/@AlexRivera" ].each do |url|
          expect(SupportPayments.profile_url?(url)).to be(true), url
        end
      end

      it "leaves every other destination exactly as it was" do
        [ "https://levelcode.ai/@alexrivera", "https://thin.ly/pricing", "https://thin.ly.evil.example/@alexrivera",
          "https://evil.example/?next=https://thin.ly/@alexrivera", "https://thin.ly/x/@alexrivera" ].each do |url|
          link = create(:link, user: user, original_url: url)

          get "/#{link.lookup_code}", headers: browser

          expect(response.headers["Location"]).to eq(url), url
          expect(link.clicks.last.uid).to be_nil
        end
      end

      it "never gives one to a bot" do
        get "/#{bio_link.lookup_code}", headers: bot

        expect(location_params).not_to have_key("tly_cid")
      end

      it "respects a guided campaign that has conversion tracking switched off" do
        campaign = launch_campaign(user, destination_url: "https://thin.ly/@alexrivera")
        campaign.update!(track_conversions: false)

        get "/#{campaign.channels.first.links.first.lookup_code}", headers: browser

        expect(location_params).not_to have_key("tly_cid")
      end
    end

    it "adds nothing while Support is switched off" do
      get "/#{bio_link.lookup_code}", headers: browser

      expect(response.headers["Location"]).to eq("https://thin.ly/@alexrivera")
      expect(bio_link.clicks.last.uid).to be_nil
    end
  end

  describe "from a click to money on the link" do
    let(:page) { make_creator_ready(user) }
    let(:bio_link) { create(:link, user: user, original_url: "https://thin.ly/@alexrivera", title: "Instagram bio") }

    before do
      enable_support_payments
      stub_checkout_session_create
      page
    end

    it "credits a paid support to the short link the supporter came through" do
      get "/#{bio_link.lookup_code}", headers: browser
      click_id = location_params.fetch("tly_cid")

      post "/api/v1/profiles/alexrivera/support", params: { quantity: 5, name: "Dana", cid: click_id }, as: :json
      support = Support.last
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(stripe_session_for(support))
      get "/api/v1/profiles/alexrivera/support/confirm", params: { session_id: support.stripe_checkout_session_id }

      expect(json["status"]).to eq("paid")
      expect(support.reload.source).to eq(kind: "link", label: "Instagram bio")
      expect(Conversion.last).to have_attributes(link_id: bio_link.id, event_name: "support", value_cents: 2_500, source: "support")

      get "/api/v1/support", headers: auth_headers(user)
      expect(json["sources"].first).to include("kind" => "link", "label" => "Instagram bio", "amount_cents" => 2_500, "supporters" => 1, "link_id" => bio_link.id)
    end

    it "shows the money in a guided campaign's report, per channel" do
      campaign = launch_campaign(user, destination_url: "https://thin.ly/@alexrivera")
      reddit = campaign.channels.find_by!(key: "reddit_ads")
      reddit.update!(status: "live", launched_at: 1.day.ago)
      reddit.spends.create!(link_campaign: campaign, amount_cents: 1_000, spent_on: Date.current)

      get "/#{reddit.links.first.lookup_code}", headers: browser
      post "/api/v1/profiles/alexrivera/support", params: { quantity: 4, cid: location_params.fetch("tly_cid") }, as: :json
      support = Support.last
      support.mark_paid!(stripe_session_for(support))

      report = CampaignReport.call(campaign)
      expect(report[:channels].find { |c| c[:key] == "reddit_ads" }).to include(conversions: 1, conversion_value_cents: 2_000, cost_per_conversion_cents: 1_000)
      expect(report[:totals]).to include(conversion_value_cents: 2_000, return_on_spend: 2.0)
      expect(support.source).to eq(kind: "channel", label: "Reddit Ads · #{campaign.name}")
    end
  end
end
