require "rails_helper"

RSpec.describe TrackedUrl do
  describe ".with_utm" do
    it "adds attribution and keeps everything else" do
      url = described_class.with_utm("https://levelcode.ai/pricing?ref=hn#plans", source: "reddit", medium: "paid_social", campaign: "launch")

      expect(url).to eq("https://levelcode.ai/pricing?ref=hn&utm_source=reddit&utm_medium=paid_social&utm_campaign=launch#plans")
    end

    it "replaces attribution that was already on the URL" do
      url = described_class.with_utm("https://a.com/?utm_source=old&x=1", source: "new", medium: "cpc", campaign: "c")

      expect(URI.decode_www_form(URI.parse(url).query).to_h).to eq("x" => "1", "utm_source" => "new", "utm_medium" => "cpc", "utm_campaign" => "c")
    end

    it "returns anything it cannot parse untouched" do
      expect(described_class.with_utm("myapp://open/thing", source: "a", medium: "b", campaign: "c")).to eq("myapp://open/thing")
      expect(described_class.with_utm("ht tp://bad url", source: "a", medium: "b", campaign: "c")).to eq("ht tp://bad url")
    end
  end

  describe ".with_click_id" do
    it "appends the click id" do
      expect(described_class.with_click_id("https://a.com/x", "abc123XYZ")).to eq("https://a.com/x?tly_cid=abc123XYZ")
    end

    it "is a no-op without one" do
      expect(described_class.with_click_id("https://a.com/x", nil)).to eq("https://a.com/x")
    end
  end
end
