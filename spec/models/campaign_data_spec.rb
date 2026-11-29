require "rails_helper"

RSpec.describe "Campaign data models", type: :model do
  let(:user) { create(:user) }

  describe ApiKey do
    it "hands out the plaintext once and stores only a digest" do
      key = described_class.generate!(user: user, name: "CI")

      expect(key.plaintext).to match(/\Atly_[A-Za-z0-9]{40}\z/)
      expect(key.token_digest).to eq(Digest::SHA256.hexdigest(key.plaintext))
      expect(key.attributes.values.map(&:to_s)).not_to include(key.plaintext)
      expect(key.token_hint).to start_with(key.plaintext[0, 8]).and end_with(key.plaintext[-4, 4])
      expect(described_class.find(key.id).plaintext).to be_nil
    end

    it "authenticates a live key and nothing else" do
      key = described_class.generate!(user: user, name: "CI")
      token = key.plaintext

      expect(described_class.authenticate(token)).to eq(key)
      expect(described_class.authenticate("#{token}x")).to be_nil
      expect(described_class.authenticate("eyJhbGciOiJIUzI1NiJ9.e30.abc")).to be_nil
      key.revoke!
      expect(described_class.authenticate(token)).to be_nil
    end
  end

  describe TrackingPixel do
    it "accepts ids in each provider's own format and normalises case" do
      expect(user.tracking_pixels.create!(provider: "meta", pixel_id: " 1234567890123456 ")).to be_persisted
      expect(user.tracking_pixels.create!(provider: "google_ads", pixel_id: "aw-123456789").pixel_id).to eq("AW-123456789")
      expect(user.tracking_pixels.create!(provider: "ga4", pixel_id: "G-AB12CD34EF")).to be_persisted
    end

    it "refuses anything that is not a plain id — the value is written into a page" do
      [ %("><script>alert(1)</script>), "123'); alert(1); ('", "12345", "javascript:alert(1)", "1234567890123456\nfoo" ].each do |bad|
        pixel = user.tracking_pixels.build(provider: "meta", pixel_id: bad)
        expect(pixel).not_to be_valid, bad.inspect
      end
      expect(user.tracking_pixels.build(provider: "myspace", pixel_id: "123456")).not_to be_valid
    end

    it "is conservative about consent by default" do
      pixel = user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")

      expect(pixel.decision_for("US")).to eq(:fire)
      expect(pixel.decision_for("DE")).to eq(:skip)
      expect(pixel.decision_for(nil)).to eq(:skip)
      expect(pixel.decision_for("GB")).to eq(:skip)
      expect(pixel.tap { |p| p.consent_mode = "ask" }.decision_for("FR")).to eq(:ask)
      expect(pixel.tap { |p| p.consent_mode = "always" }.decision_for("FR")).to eq(:fire)
    end
  end

  describe Conversion do
    let(:campaign) { launch_campaign(user) }
    let(:link) { campaign.channels.first.links.first }
    let(:click) { Click.create!(link: link, is_bot: false, uid: "click-uid-0001") }

    it "inherits the campaign, channel and currency from the click's link" do
      conversion, created = described_class.record_for_click!(click, event_name: "Sign Up!", value_cents: 4_900)

      expect(created).to be(true)
      expect(conversion).to have_attributes(
        link_campaign_id: campaign.id, campaign_channel_id: link.campaign_channel_id,
        event_name: "sign_up", value_cents: 4_900, currency: "USD"
      )
    end

    it "counts the same order once" do
      first, = described_class.record_for_click!(click, event_name: "purchase", external_id: "order-1")
      again, created = described_class.record_for_click!(click, event_name: "purchase", external_id: "order-1")

      expect(created).to be(false)
      expect(again).to eq(first)
      expect(described_class.count).to eq(1)
    end

    it "stops a runaway page from inflating the numbers" do
      described_class::MAX_PER_CLICK.times { described_class.record_for_click!(click) }

      expect(described_class.record_for_click!(click)).to eq([ nil, false ])
      expect(described_class.where(click_id: click.id).count).to eq(described_class::MAX_PER_CLICK)
    end
  end

  describe LinkCampaign do
    it "leaves classic campaigns exactly as they were" do
      campaign = user.link_campaigns.create!(name: "Newsletter links")

      expect(campaign).to have_attributes(guided?: false, budget_cents: 0, currency: "USD", plan: {})
    end

    it "will not let the budget drop below what the channels already hold" do
      campaign = launch_campaign(user)
      allocated = campaign.channels.sum(:budget_cents)

      expect(campaign.update(budget_cents: allocated - 100)).to be(false)
      expect(campaign.errors[:budget_cents].first).to include("already allocated")
      expect(campaign.reload.update(budget_cents: allocated)).to be(true)
    end
  end

  describe "a link's campaign" do
    let(:campaign) { launch_campaign(user) }
    let(:channel) { campaign.channels.first }
    let(:link) { channel.links.first }
    let(:stranger) { create(:user) }

    it "must belong to the link's owner: a new link falls back to their Default campaign" do
      default = stranger.link_campaigns.find_by(default: true)

      link = Link.create!(user: stranger, original_url: "https://example.org", link_campaign_id: campaign.id)

      expect(link.link_campaign).to eq(default)
      expect(campaign.links.where(user_id: stranger.id)).to be_empty
    end

    it "must belong to the link's owner: a move is refused" do
      own = Link.create!(user: stranger, original_url: "https://example.org")

      expect(own.update(link_campaign_id: campaign.id)).to be(false)
      expect(own.errors[:link_campaign]).to include("was not found on this account")
      expect(own.reload.link_campaign).to eq(stranger.link_campaigns.find_by(default: true))
    end

    it "treats a campaign id that does not exist the same way, without tripping the foreign key" do
      missing = LinkCampaign.maximum(:id).to_i + 1_000

      created = Link.create!(user: user, original_url: "https://example.org", link_campaign_id: missing)
      expect(created.link_campaign).to eq(user.link_campaigns.find_by(default: true))

      expect(created.update(link_campaign_id: missing)).to be(false)
      expect(created.errors[:link_campaign]).to include("was not found on this account")
    end

    it "leaves its channel when it moves to another campaign" do
      other = user.link_campaigns.create!(name: "Newsletter")

      link.update!(link_campaign: other)

      expect(link.reload).to have_attributes(link_campaign_id: other.id, campaign_channel_id: nil)
      expect(CampaignReport.call(campaign)[:channels].find { |c| c[:id] == channel.id }[:links]).to be_empty
    end

    it "keeps its channel through unrelated edits" do
      link.update!(title: "Renamed")

      expect(link.reload.campaign_channel_id).to eq(channel.id)
    end

    it "only ever fires pixels that belong to its owner" do
      own = user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")
      foreign = stranger.tracking_pixels.create!(provider: "meta", pixel_id: "6543210987654321")
      campaign.pixel_attachments.create!(tracking_pixel: own)
      # Not reachable through the API; written directly to prove the second guard.
      PixelAttachment.new(tracking_pixel: foreign, attachable: campaign).save!(validate: false)

      expect(link.firing_pixels).to eq([ own ])
    end
  end

  describe "deleting an account" do
    before { StripeMock.start }
    after { StripeMock.stop }

    it "takes campaign data, pixels and keys with it without tripping a foreign key" do
      campaign = launch_campaign(user)
      channel = campaign.channels.first
      link = channel.links.first
      click = Click.create!(link: link, is_bot: false, uid: "uid-to-delete-1")
      Conversion.record_for_click!(click)
      channel.spends.create!(link_campaign: campaign, amount_cents: 100, spent_on: Date.current)
      pixel = user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")
      campaign.pixel_attachments.create!(tracking_pixel: pixel)
      link.pixel_attachments.create!(tracking_pixel: pixel)
      ApiKey.generate!(user: user, name: "x")
      CopilotRun.create!(user: user, link_campaign: campaign, kind: "plan")

      expect { user.destroy! }.not_to raise_error
      [ CampaignChannel, CampaignSpend, Conversion, TrackingPixel, PixelAttachment, ApiKey, CopilotRun ].each do |model|
        expect(model.count).to eq(0), "#{model} rows left behind"
      end
    end

    it "keeps a campaign's links and their conversions when only the campaign is deleted" do
      campaign = launch_campaign(user)
      link = campaign.channels.first.links.first
      Conversion.record_for_click!(Click.create!(link: link, is_bot: false, uid: "uid-to-keep-01"))

      campaign.destroy!

      expect(link.reload).to have_attributes(link_campaign_id: nil, campaign_channel_id: nil)
      expect(Conversion.first).to have_attributes(link_id: link.id, link_campaign_id: nil, campaign_channel_id: nil)
    end
  end
end
