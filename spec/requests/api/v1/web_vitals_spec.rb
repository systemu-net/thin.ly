require "rails_helper"

# Page speed from real visits (CREATOR_PAGES.md §12): "LCP ≤ 1.8 s, INP ≤ 200 ms,
# CLS ≤ 0.05 at p75 on phones".
RSpec.describe "Web Vitals", type: :request do
  include AuthHelpers

  def send_vitals(metrics, page: "profile", device: "phone", agent: "Mozilla/5.0 (iPhone) Safari")
    post "/api/v1/vitals", params: { page: page, device: device, metrics: metrics }, headers: { "User-Agent" => agent }, as: :json
  end

  describe "collecting" do
    it "counts each value into its day's range, with nothing about the visitor" do
      send_vitals({ LCP: 1432.6, INP: 96, CLS: 0.023, FCP: 880, TTFB: 212 })
      send_vitals({ LCP: 1499.9 })

      expect(response).to have_http_status(:no_content)
      rows = WebVitalBucket.order(:metric, :bucket).pluck(:metric, :page, :device, :bucket, :count)
      expect(rows).to eq([
        [ "CLS", "profile", "phone", 20, 1 ],
        [ "FCP", "profile", "phone", 800, 1 ],
        [ "INP", "profile", "phone", 75, 1 ],
        [ "LCP", "profile", "phone", 1400, 2 ],
        [ "TTFB", "profile", "phone", 200, 1 ]
      ])
      expect(WebVitalBucket.column_names).not_to include("ip", "user_id", "user_agent")
    end

    it "drops what can't be a measurement, and says so when nothing is left" do
      send_vitals({ LCP: -5, CLS: 99, INP: "fast", FID: 12 })
      expect(response).to have_http_status(:unprocessable_content)

      send_vitals({ LCP: 900 }, page: "dashboard")
      expect(response).to have_http_status(:unprocessable_content)

      send_vitals({ LCP: 900 }, device: "fridge")
      expect(response).to have_http_status(:unprocessable_content)

      expect(WebVitalBucket.count).to eq(0)
    end

    it "keeps anything slower than the top range in the top range" do
      send_vitals({ LCP: 45_000 })

      expect(WebVitalBucket.last.bucket).to eq(10_000)
    end

    it "ignores crawlers and stops a flood from one place" do
      send_vitals({ LCP: 900 }, agent: "Googlebot/2.1")
      expect(WebVitalBucket.count).to eq(0)

      with_fake_redis do
        travel_to(Time.utc(2026, 11, 28, 12, 0, 59)) do
          30.times { send_vitals({ LCP: 900 }) }
          expect(response).to have_http_status(:no_content)

          send_vitals({ LCP: 900 })
          expect(response).to have_http_status(:too_many_requests)
        end

        travel_to(Time.utc(2026, 11, 28, 12, 1, 0)) do
          send_vitals({ LCP: 900 })
          expect(response).to have_http_status(:no_content)
        end
      end
    end
  end

  describe "the report" do
    let(:admin) { create(:user, role: "admin") }

    def visits(metric, values, page: "profile", device: "phone", on: Date.current)
      values.each { |value| WebVitals.record!(page: page, device: device, metrics: { metric => value }, on: on) }
    end

    it "is for admins only" do
      get "/api/v1/admin/web_vitals", headers: auth_headers(create(:user))
      expect(response).to have_http_status(:not_found)

      get "/api/v1/admin/web_vitals", headers: auth_headers(create(:user, role: "sales"))
      expect(response).to have_http_status(:not_found)

      get "/api/v1/admin/web_vitals"
      expect(response).to have_http_status(:unauthorized)
    end

    it "reads p75 back to within one range, and judges it against the target" do
      visits("LCP", Array.new(60) { |i| 1000 + (i * 10) })          # 1000..1590 ms: p75 ≤ 1500
      visits("CLS", Array.new(60) { 0.12 })                          # every visit shifts: p75 ≤ 0.13
      visits("INP", [ 80, 90 ])                                       # only two visits

      get "/api/v1/admin/web_vitals", params: { days: 7 }, headers: auth_headers(admin)

      body = response.parsed_body
      expect(body).to include("days" => 7, "min_samples" => 50)
      phone = ->(name) { body["metrics"].find { |m| m["name"] == name }["results"].find { |r| r["device"] == "phone" && r["page"] == "all" } }
      expect(phone.call("LCP")).to include("samples" => 60, "p75" => 1500, "verdict" => "pass")
      expect(phone.call("CLS")).to include("samples" => 60, "p75" => 0.13, "verdict" => "fail")
      expect(phone.call("INP")).to include("samples" => 2, "verdict" => "too_few")
      expect(body["metrics"].find { |m| m["name"] == "CLS" }["target"]).to eq(0.05)
    end

    it "keeps phones, desktops, page kinds and the window apart" do
      visits("LCP", [ 900 ] * 3, page: "post")
      visits("LCP", [ 3000 ] * 3, device: "desktop")
      visits("LCP", [ 5000 ] * 3, on: 40.days.ago.to_date)

      get "/api/v1/admin/web_vitals", params: { days: 28 }, headers: auth_headers(admin)

      lcp = response.parsed_body["metrics"].find { |m| m["name"] == "LCP" }["results"]
      expect(lcp.find { |r| r["device"] == "phone" && r["page"] == "post" }).to include("samples" => 3, "p75" => 1000)
      expect(lcp.find { |r| r["device"] == "phone" && r["page"] == "profile" }).to include("samples" => 0, "p75" => nil)
      expect(lcp.find { |r| r["device"] == "desktop" && r["page"] == "all" }).to include("samples" => 3, "p75" => 3100)
    end
  end
end
