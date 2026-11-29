require "rails_helper"

RSpec.describe "Conversions API", type: :request do
  let!(:user) { create(:user) }
  let!(:campaign) { launch_campaign(user) }
  let(:channel) { campaign.channels.find_by!(key: "reddit_ads") }
  let(:link) { channel.links.first }
  let!(:click) { Click.create!(link: link, is_bot: false, uid: "Ab3dEf6hIj9kLmN0") }

  describe "POST /api/v1/conversions/track (browser beacon)" do
    def beacon(payload, headers = {})
      post "/api/v1/conversions/track", params: payload.to_json, headers: { "CONTENT_TYPE" => "text/plain" }.merge(headers)
    end

    it "credits the conversion to the click's link, channel and campaign" do
      expect { beacon(cid: click.uid, event: "signup", value: 29, currency: "usd", id: "user-77") }.to change(Conversion, :count).by(1)

      expect(response).to have_http_status(:accepted)
      expect(Conversion.last).to have_attributes(
        click_id: click.id, link_id: link.id, campaign_channel_id: channel.id, link_campaign_id: campaign.id,
        event_name: "signup", value_cents: 2_900, currency: "USD", external_id: "user-77", source: "pixel"
      )
    end

    it "counts a repeated report once" do
      2.times { beacon(cid: click.uid, event: "purchase", id: "order-1") }

      expect(Conversion.count).to eq(1)
    end

    it "gives nothing away about ids it does not know" do
      expect { beacon(cid: "Zz9" * 5, event: "signup") }.not_to change(Conversion, :count)
      expect(response).to have_http_status(:accepted)
      expect(response.body).to be_blank

      expect { beacon(cid: "'; DROP TABLE clicks;--") }.not_to change(Conversion, :count)
      expect(response).to have_http_status(:accepted)
    end

    it "records the conversion when the click row lands just after the beacon" do
      late_uid = "LateClick0000001"
      allow(ConversionJob).to receive(:perform_in) do |_delay, uid, attributes, attempt|
        Click.create!(link: link, is_bot: false, uid: late_uid) # the ClickJob catching up
        ConversionJob.new.perform(uid, attributes, attempt)
      end

      expect { beacon(cid: late_uid, event: "signup") }.to change(Conversion, :count).by(1)
      expect(Conversion.last.click.uid).to eq(late_uid)
    end

    it "gives up quietly on an id that never turns up" do
      expect { ConversionJob.new.perform("NeverSeen0000001", { "event_name" => "signup" }, ConversionJob::MAX_ATTEMPTS) }
        .not_to change(Conversion, :count)
    end

    it "answers the preflight from any site, since the snippet runs on customers' own pages" do
      process :options, "/api/v1/conversions/track", headers: {
        "Origin" => "https://shop.example", "Access-Control-Request-Method" => "POST", "Access-Control-Request-Headers" => "content-type"
      }

      expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
    end

    it "survives garbage" do
      post "/api/v1/conversions/track", params: "{not json", headers: { "CONTENT_TYPE" => "text/plain" }
      expect(response).to have_http_status(:accepted)
    end
  end

  describe "POST /api/v1/conversions (server to server)" do
    let(:key) { ApiKey.generate!(user: user, name: "backend") }
    let(:headers) { { "Authorization" => "Bearer #{key.plaintext}" } }

    it "records a conversion for one of the caller's clicks" do
      post "/api/v1/conversions", params: { click_id: click.uid, event: "purchase", value: "149.00", external_id: "order-9" }, headers: headers, as: :json

      expect(response).to have_http_status(:created)
      expect(json["conversion"]).to include("event" => "purchase", "value_cents" => 14_900, "campaign_id" => campaign.id, "source" => "api")
      expect(json["created"]).to be(true)
    end

    it "is idempotent on the external id" do
      2.times { post "/api/v1/conversions", params: { click_id: click.uid, event: "purchase", external_id: "order-9" }, headers: headers, as: :json }

      expect(response).to have_http_status(:ok)
      expect(json["created"]).to be(false)
      expect(Conversion.count).to eq(1)
    end

    it "will not credit a click on someone else's link" do
      stranger = ApiKey.generate!(user: create(:user), name: "x")

      post "/api/v1/conversions", params: { click_id: click.uid }, headers: { "Authorization" => "Bearer #{stranger.plaintext}" }, as: :json

      expect(response).to have_http_status(:not_found)
      expect(Conversion.count).to eq(0)
    end

    it "requires authentication" do
      post "/api/v1/conversions", params: { click_id: click.uid }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "GET /api/v1/conversions" do
    it "lists the account's conversions, newest first" do
      Conversion.record_for_click!(click, event_name: "signup")
      other_link = create(:link, user: create(:user))
      Conversion.record_for_click!(Click.create!(link: other_link, is_bot: false, uid: "OtherUsersClick1"), event_name: "signup")

      get "/api/v1/conversions", params: { campaign_id: campaign.id }, headers: auth_headers(user)

      expect(json["conversions"].size).to eq(1)
      expect(json["conversions"].first).to include("event" => "signup", "channel_id" => channel.id)
    end
  end
end
