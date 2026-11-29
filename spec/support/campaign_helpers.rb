# Shared setup for specs that exercise guided campaigns.
module CampaignHelpers
  BROWSER_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36".freeze
  BOT_UA = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)".freeze

  BRIEF = {
    goal: "signups", budget: 500, destination_url: "https://levelcode.ai", audience: "developers",
    brand_name: "LevelCode", offer: "An AI-native code editor for macOS", days: 14
  }.freeze

  # Link creation queues a Safe Browsing scan and a QR render; neither belongs
  # in these specs.
  def stub_link_jobs
    allow(LinkScannerJob).to receive(:perform_async).and_return(true)
    allow(QrCodeGeneratorJob).to receive(:perform_async).and_return(true)
  end

  def launch_campaign(user, **overrides)
    stub_link_jobs
    CampaignLauncher.call(user: user, brief: BRIEF.merge(overrides).merge(budget_cents: ((overrides[:budget] || BRIEF[:budget]) * 100).to_i))
  end

  def add_clicks(link, humans: 0, bots: 0, at: Time.current)
    humans.times { |i| Click.create!(link: link, is_bot: false, ip_address: "203.0.113.#{i % 250}", created_at: at) }
    bots.times { Click.create!(link: link, is_bot: true, ip_address: "198.51.100.9", created_at: at) }
  end

  def json = JSON.parse(response.body)
end

RSpec.configure do |config|
  config.include CampaignHelpers
end
