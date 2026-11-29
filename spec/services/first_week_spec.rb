require "rails_helper"

RSpec.describe FirstWeek do
  before { ActionMailer::Base.deliveries.clear }

  describe ".guide" do
    it "lists the five first steps and ticks off what the account has done" do
      user = create(:user)
      guide = described_class.guide(user)
      expect(guide).to include(done: 0, total: 5, next: "link", hidden: false)
      expect(guide[:steps].first).to include(title: "Make your first short link", cta: "Make a link", path: "/")
      expect(guide[:steps].find { |s| s[:key] == "page" }[:path]).to eq("/@#{user.profile.handle}")

      link = user.links.create!(original_url: "https://example.com/menu")
      user.profile.profile_links.create!(link: link)
      user.update_columns(first_click_at: 1.hour.ago)
      guide = described_class.guide(user.reload)
      expect(guide).to include(done: 3, next: "campaign")
    end

    it "stays hidden once closed" do
      user = create(:user)
      described_class.hide!(user)
      expect(described_class.guide(user.reload)[:hidden]).to be(true)
    end
  end

  describe ".first_click!" do
    let(:user) { create(:user).tap { |u| u.profile.update!(display_name: "Tara") } }
    let(:link) { user.links.create!(original_url: "https://tacos.example.com/menu", title: "Taco menu") }

    def click(bot: false)
      link.clicks.create!(is_bot: bot, city: "Austin", country_name: "United States", device_type: "mobile")
    end

    it "emails the first human click once, and never for a bot" do
      ActionMailer::Base.deliveries.clear
      expect(described_class.first_click!(link, click(bot: true))).to be(false)
      expect(described_class.first_click!(link, click)).to be(true)
      expect(described_class.first_click!(link, click)).to be(false)

      mails = ActionMailer::Base.deliveries.select { |m| m.subject == "Your thin.ly link just got its first click" }
      expect(mails.size).to eq(1)
      expect(mails.first.body.to_s).to include("Hi Tara,").and include("Taco menu").and include("in Austin, United States")
        .and include("on a phone")
      expect(user.reload.first_click_at).to be_present
    end

    it "fires from the click job itself" do
      ActionMailer::Base.deliveries.clear
      ClickJob.new.perform(link.lookup_code, "203.0.113.9", "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", nil)
      expect(ActionMailer::Base.deliveries.map(&:subject)).to include("Your thin.ly link just got its first click")
    end
  end
end
