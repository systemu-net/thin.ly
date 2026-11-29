require "rails_helper"

# What a click on a campaign link does on its way through: get a click id for
# conversion attribution, and — when the customer has attached retargeting
# pixels — pass through the pixel bridge. Neither may ever happen to a bot, and
# a plain link must behave exactly as it always has.
RSpec.describe "Campaign link redirects", type: :request do
  let!(:user) { create(:user) }
  let(:browser) { { "User-Agent" => CampaignHelpers::BROWSER_UA } }
  let(:bot) { { "User-Agent" => CampaignHelpers::BOT_UA } }

  def location_params
    URI.decode_www_form(URI.parse(response.headers["Location"]).query.to_s).to_h
  end

  describe "a plain link" do
    let(:link) { create(:link, user: user, original_url: "https://levelcode.ai/docs?x=1") }

    it "redirects untouched and stores no click id" do
      get "/#{link.lookup_code}", headers: browser

      expect(response).to have_http_status(:found)
      expect(response.headers["Location"]).to eq("https://levelcode.ai/docs?x=1")
      expect(link.clicks.last).to have_attributes(uid: nil, is_bot: false)
    end

    # A link made from the quick shortener, the extension, MCP or the API has
    # link controls off, and pausing it on the Links page used to change only
    # the label. It has to stop the click like it does for any other link.
    it "stops redirecting once it is paused, even with link controls off" do
      expect(link.governance_enabled).to be(false)
      link.transition_to!("paused", user: user, reason: "spec")

      get "/#{link.lookup_code}", headers: browser

      expect(response).to redirect_to(link_not_found_path)
      expect(link.clicks.count).to eq(0)
    end

    it "sends a paused link to its fallback address when it has one" do
      link.update!(paused_redirect_url: "https://levelcode.ai/back-soon")
      link.transition_to!("paused", user: user, reason: "spec")

      get "/#{link.lookup_code}", headers: browser

      expect(response.headers["Location"]).to eq("https://levelcode.ai/back-soon")
    end

    it "stops at its click cap and its expiry date" do
      link.update_columns(click_cap: 2, clicks_count: 2)
      get "/#{link.lookup_code}", headers: browser
      expect(response).to redirect_to(link_not_found_path)

      link.update_columns(click_cap: nil, expires_at: 1.minute.ago)
      get "/#{link.lookup_code}", headers: browser
      expect(response).to redirect_to(link_not_found_path)
    end
  end

  describe "a guided campaign link" do
    let(:campaign) { launch_campaign(user) }
    let(:link) { campaign.channels.find_by!(key: "reddit_ads").links.first }

    it "hands the destination a click id and stores the same id on the click" do
      get "/#{link.lookup_code}", headers: browser

      expect(response).to have_http_status(:found)
      uid = location_params.fetch("tly_cid")
      expect(uid).to match(/\A[A-Za-z0-9_-]{16}\z/)
      expect(location_params).to include("utm_source" => "reddit")
      expect(response.headers["Location"]).to start_with("https://levelcode.ai?")
      expect(link.clicks.last.uid).to eq(uid)
    end

    it "gives each click its own id" do
      ids = Array.new(3) { get("/#{link.lookup_code}", headers: browser); location_params["tly_cid"] }

      expect(ids.uniq.size).to eq(3)
    end

    it "lets that id be turned into a conversion end to end" do
      get "/#{link.lookup_code}", headers: browser
      uid = location_params["tly_cid"]

      post "/api/v1/conversions/track", params: { cid: uid, event: "signup" }.to_json, headers: { "CONTENT_TYPE" => "text/plain" }

      expect(Conversion.last).to have_attributes(link_campaign_id: campaign.id, event_name: "signup")
      expect(CampaignReport.call(campaign)[:totals]).to include(visitors: 1, conversions: 1)
    end

    it "gives crawlers and preview fetchers the plain redirect: no id, counted as a bot" do
      get "/#{link.lookup_code}", headers: bot

      expect(response).to have_http_status(:found)
      expect(location_params).not_to have_key("tly_cid")
      expect(link.clicks.last).to have_attributes(uid: nil, is_bot: true)
    end

    it "adds nothing when the customer has switched conversion tracking off" do
      campaign.update!(track_conversions: false)

      get "/#{link.lookup_code}", headers: browser

      expect(location_params).not_to have_key("tly_cid")
    end

    it "still honours a paused campaign" do
      campaign.pause_all!(user: user)

      get "/#{link.lookup_code}", headers: browser

      expect(response).to redirect_to(link_not_found_path)
    end
  end

  describe "the pixel bridge" do
    let(:campaign) { launch_campaign(user) }
    let(:link) { campaign.channels.find_by!(key: "reddit_ads").links.first }
    let!(:pixel) { user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456") }

    before { campaign.pixel_attachments.create!(tracking_pixel: pixel) }

    def from(country) = browser.merge("CloudFront-Viewer-Country" => country)
    def bridge_data(attribute) = JSON.parse(Nokogiri::HTML(response.body).at_css("body")[attribute])

    it "loads the pixel and carries the visitor on, for a visitor outside the regulated regions" do
      get "/#{link.lookup_code}", headers: from("US")

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["X-Robots-Tag"]).to include("noindex")
      expect(bridge_data("data-fire")).to eq([ { "p" => "meta", "id" => "1234567890123456" } ])
      expect(bridge_data("data-ask")).to eq([])

      destination = Nokogiri::HTML(response.body).at_css("body")["data-destination"]
      expect(destination).to start_with("https://levelcode.ai?").and include("tly_cid=")
      expect(link.clicks.count).to eq(1)
    end

    it "skips the pixel entirely for a visitor in the EU, UK or Switzerland by default" do
      %w[DE FR GB CH].each do |country|
        get "/#{link.lookup_code}", headers: from(country)

        expect(response).to have_http_status(:found), country
      end
    end

    it "treats an unknown location as regulated rather than guessing" do
      get "/#{link.lookup_code}", headers: browser

      expect(response).to have_http_status(:found)
    end

    it "asks first when the customer chose that, and loads nothing until the visitor answers" do
      pixel.update!(consent_mode: "ask")

      get "/#{link.lookup_code}", headers: from("DE")

      expect(response).to have_http_status(:ok)
      expect(bridge_data("data-fire")).to eq([])
      expect(bridge_data("data-ask")).to eq([ { "p" => "meta", "id" => "1234567890123456" } ])
      expect(response.body).to include("Continue without")
    end

    it "fires everywhere only when the customer has said they hold consent" do
      pixel.update!(consent_mode: "always")

      get "/#{link.lookup_code}", headers: from("DE")

      expect(bridge_data("data-fire").size).to eq(1)
    end

    it "never shows a bot the bridge" do
      get "/#{link.lookup_code}", headers: bot.merge("CloudFront-Viewer-Country" => "US")

      expect(response).to have_http_status(:found)
    end

    it "goes back to a plain redirect when the pixel is paused" do
      pixel.update!(active: false)

      get "/#{link.lookup_code}", headers: from("US")

      expect(response).to have_http_status(:found)
    end

    it "fires a pixel attached to a single link outside any guided campaign" do
      solo = create(:link, user: user, original_url: "https://partner.example/offer")
      solo.pixel_attachments.create!(tracking_pixel: pixel)

      get "/#{solo.lookup_code}", headers: from("US")

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css("body")["data-destination"]).to eq("https://partner.example/offer")
    end

    it "escapes the destination, so a hostile URL cannot break out of the page" do
      nasty = create(:link, user: user, original_url: %(https://evil.example/?q="><script>alert(1)</script>&x='))
      nasty.pixel_attachments.create!(tracking_pixel: pixel)

      get "/#{nasty.lookup_code}", headers: from("US")

      expect(response.body).not_to include("<script>alert(1)</script>")
      expect(Nokogiri::HTML(response.body).at_css("body")["data-destination"]).to eq(nasty.original_url)
    end

    it "never navigates by script to a non-web destination" do
      odd = create(:link, user: user, original_url: "javascript://evil.example/%0aalert(document.domain)")
      odd.pixel_attachments.create!(tracking_pixel: pixel)

      get "/#{odd.lookup_code}", headers: from("US")

      expect(response).to have_http_status(:found)
      expect(response.body).not_to include("data-fire")
    end
  end

  describe "GET /t.js" do
    it "serves the conversion snippet as cacheable JavaScript" do
      get "/t.js"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/javascript")
      expect(response.headers["Cache-Control"]).to include("public").and include("max-age=3600")
      expect(response.body).to include("tly_cid").and include("/api/v1/conversions/track")
    end
  end
end
