# A demo account with a campaign that is already nine days in, so every screen
# of the guided-campaign product has something real to show: paced spend, real
# visitors next to filtered bots, conversions, verdicts and next-best actions.
#
#   bin/rails thinly:demo:seed    # create (or rebuild) the demo account
#   bin/rails thinly:demo:reset   # remove it again
#
# Development and test only. Sign in with the address and password below — they
# exist for this local account and nothing else. The task never reaches Stripe
# (the user is created with a placeholder customer id), never uploads an avatar
# and never calls an AI model; clicks and conversions are synthetic rows.
require "active_support/testing/time_helpers"

namespace :thinly do
  namespace :demo do
    DEMO_EMAIL = "demo@thinly.test".freeze
    DEMO_PASSWORD = "thinly-demo-2026".freeze
    DEMO_STRIPE_ID = "cus_demo_local".freeze

    desc "Create (or rebuild) a local demo account with a running guided campaign"
    task seed: :environment do
      abort "thinly:demo is for development only." if Rails.env.production?

      Rake::Task["thinly:demo:reset"].invoke
      seeder = ThinlyDemoSeeder.new(email: DEMO_EMAIL, password: DEMO_PASSWORD, stripe_id: DEMO_STRIPE_ID)
      seeder.call
      puts "Demo account ready: #{DEMO_EMAIL} (password is in lib/tasks/demo.rake)."
      puts "  #{seeder.summary}"
    end

    desc "Remove the local demo account and everything it owns"
    task reset: :environment do
      abort "thinly:demo is for development only." if Rails.env.production?

      user = User.find_by(email: DEMO_EMAIL)
      next unless user

      # A placeholder customer id must never be sent to Stripe for deletion.
      user.update_columns(stripe_id: nil)
      user.destroy!
      puts "Removed #{DEMO_EMAIL}."
    end
  end
end

# Kept out of app/ on purpose: it exists only for the rake task above.
class ThinlyDemoSeeder
  include ActiveSupport::Testing::TimeHelpers

  DAYS_IN = 9

  COUNTRIES = [
    [ "United States", "US", 38 ], [ "Germany", "DE", 11 ], [ "United Kingdom", "GB", 10 ], [ "India", "IN", 9 ],
    [ "Canada", "CA", 7 ], [ "Netherlands", "NL", 5 ], [ "Ukraine", "UA", 5 ], [ "Brazil", "BR", 4 ],
    [ "France", "FR", 4 ], [ "Australia", "AU", 3 ], [ "Poland", "PL", 2 ], [ "Japan", "JP", 2 ]
  ].freeze

  DEVICES = [ [ "desktop", 61 ], [ "mobile", 34 ], [ "tablet", 5 ] ].freeze
  BROWSERS = [ [ "Chrome", 58 ], [ "Safari", 22 ], [ "Firefox", 14 ], [ "Edge", 6 ] ].freeze

  # channel key => [human clicks, bot hits, referrer, logged spend in cents (nil = leave it estimated), conversions]
  ACTIVITY = {
    "reddit_ads"     => [ 196, 41, "https://www.reddit.com/", 11_800, 14 ],
    "newsletter"     => [ 61, 4, nil, 14_500, 6 ],
    "x_ads"          => [ 38, 63, "https://t.co/", nil, 1 ],
    "organic_social" => [ 44, 9, "https://www.linkedin.com/", nil, 2 ],
    "communities"    => [ 131, 17, "https://news.ycombinator.com/", nil, 11 ]
  }.freeze

  def initialize(email:, password:, stripe_id:)
    @email = email
    @password = password
    @stripe_id = stripe_id
    @random = Random.new(42)
    @click_sequence = 0
  end

  # The demo's links are never scanned or given QR codes: those jobs call
  # Google Safe Browsing and object storage, and this account is local-only.
  # Applies to this rake process only.
  module QuietLauncher
    private

    def enqueue_link_jobs(_links) = nil
  end

  def call
    CampaignLauncher.prepend(QuietLauncher) unless CampaignLauncher < QuietLauncher
    @user = create_user
    travel_to(DAYS_IN.days.ago.change(hour: 9)) { @campaign = launch_running_campaign }
    bring_to_life(@campaign)
    @draft = launch_fresh_campaign
    create_plain_links
    seed_support(@campaign)
    self
  end

  def summary
    report = CampaignReport.call(@campaign)
    "#{@campaign.name}: #{report[:totals][:visitors]} visitors, #{report[:totals][:conversions]} conversions, " \
      "#{report[:insights].size} next actions. Second campaign \"#{@draft.name}\" is waiting to be launched."
  end

  private

  def create_user
    user = User.new(email: @email, password: @password, terms_accepted: true, stripe_id: @stripe_id)
    # The default avatar is rendered and uploaded to object storage, and a new
    # account emails the operators a minute later; neither belongs to a demo.
    user.define_singleton_method(:generate_default_avatar) { true }
    user.define_singleton_method(:send_created_email) { true }
    user.save!
    # Room for two campaigns' worth of links without tripping the Free quota.
    user.plan.update!(links: 300, campaigns: 10)
    user
  end

  def launch_running_campaign
    CampaignLauncher.call(user: @user, brief: {
      goal: "signups", budget_cents: 50_000, destination_url: "https://levelcode.ai", audience: "developers",
      brand_name: "LevelCode", days: 14,
      offer: "An open-source, AI-native code editor for macOS that reads your codebase and reviews its own changes"
    })
  end

  def launch_fresh_campaign
    CampaignLauncher.call(user: @user, brief: {
      goal: "awareness", budget_cents: 25_000, destination_url: "https://thin.ly", audience: "b2b",
      brand_name: "thin.ly", days: 14, offer: "Turn a marketing budget into a campaign that proves itself"
    })
  end

  def create_plain_links
    [ [ "https://levelcode.ai/docs", "LevelCode docs" ], [ "https://github.com/levelcode", "GitHub" ] ].each do |url, title|
      link = Link.create!(user: @user, original_url: url, title: title)
      @user.plan.api_requests.create!(logable: link)
      insert_clicks(link, humans: @random.rand(20..60), bots: @random.rand(2..8), referrer: nil, since: 20.days.ago)
    end
  end

  def bring_to_life(campaign)
    channels = campaign.channels.index_by(&:key)

    ACTIVITY.each do |key, (humans, bots, referrer, spend, conversions)|
      channel = channels[key] or next
      launched = campaign.created_at + (key == "x_ads" ? 3.days : @random.rand(2..20).hours)
      channel.update!(status: "live", launched_at: launched,
                      checklist: channel.checklist.map { |step| step.merge("done" => true) })
      link = channel.links.first
      insert_clicks(link, humans: humans, bots: bots, referrer: referrer, since: launched)
      record_conversions(link, conversions)

      next unless spend

      days = key == "newsletter" ? [ campaign.created_at.to_date + 1 ] : (campaign.created_at.to_date..Date.current).to_a
      share = spend / days.size
      days.each_with_index do |day, i|
        amount = i == days.size - 1 ? spend - share * (days.size - 1) : share
        channel.spends.create!(link_campaign: campaign, amount_cents: amount, spent_on: day, source: "manual")
      end
    end

    pixel = @user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456", name: "Main site pixel")
    campaign.pixel_attachments.create!(tracking_pixel: pixel)
  end

  # Clicks ramp up from the launch day and thin out at night, like real traffic.
  def insert_clicks(link, humans:, bots:, referrer:, since:)
    span = [ (Time.current - since).to_i, 3600 ].max
    rows = []
    [ [ humans, false ], [ bots, true ] ].each do |amount, bot|
      amount.times do
        at = since + (span * (@random.rand**0.75)).to_i
        at = at.change(hour: weighted([ [ 9, 3 ], [ 11, 5 ], [ 14, 6 ], [ 16, 6 ], [ 19, 4 ], [ 22, 2 ], [ 2, 1 ] ]))
        at = [ at, Time.current - @random.rand(60..3600) ].min
        country, code, = weighted_row(COUNTRIES)
        device = weighted(DEVICES)
        @click_sequence += 1
        rows << {
          link_id: link.id, is_bot: bot, created_at: at, updated_at: at,
          ip_address: "203.0.#{@click_sequence / 250 % 250}.#{@click_sequence % 250}",
          referrer: bot ? nil : referrer,
          country: code, country_name: country,
          device_type: bot ? "bot" : device,
          is_mobile: device == "mobile", is_tablet: device == "tablet", is_desktop: device == "desktop",
          browser: bot ? "Unknown" : weighted(BROWSERS), os: device == "desktop" ? "macOS" : "iOS",
          user_agent: bot ? "Mozilla/5.0 (compatible; ExampleBot/1.0)" : "Mozilla/5.0 (demo)"
        }
      end
    end
    Click.insert_all(rows) if rows.any?
    Link.reset_counters(link.id, :clicks)
  end

  def record_conversions(link, amount)
    link.clicks.where(is_bot: false).order(:created_at).limit(amount).each_with_index do |click, i|
      click.update_columns(uid: "demo#{link.id}c#{i.to_s.rjust(6, '0')}")
      Conversion.record_for_click!(click, event_name: "signup", occurred_at: click.created_at + @random.rand(60..1800), source: "pixel")
    end
  end

  # thin.ly Support: a creator page that is taking support, with supporters who
  # arrived through campaign links, a bio link, a tagged link and directly — so
  # "where your supporters came from" has something to say. The Stripe account
  # id is a placeholder; no payment here ever touched Stripe.
  SUPPORTERS = [
    [ "Ada", 3, "The agent mode saved me a weekend. Thank you!", "reddit_ads" ],
    [ "@devon_k", 1, "Found you through the HN thread — great work.", "communities" ],
    [ "Priya", 5, "Take my money and keep shipping.", "newsletter" ],
    [ "Someone", 1, nil, "communities" ],
    [ "Marta", 2, "Switched our whole team over last week.", "bio" ],
    [ "Jonas", 1, "For the next dev log.", "bio" ],
    [ "Lee", 3, nil, "utm" ],
    [ "Sam", 1, "Small thanks for a big tool.", "direct" ],
    [ "Ines", 2, "Docs are excellent.", "reddit_ads" ],
    [ "Tomás", 10, "I run a four-person agency and we moved every client project over in a single afternoon. " \
                   "The thing nobody mentions is how calm it makes the review step: the agent explains what it " \
                   "changed and why, so I can actually read a diff before lunch instead of after midnight.\n\n" \
                   "Ten coffees is the least I can do. Please never add a paywall to the local mode.", "reddit_ads" ],
    [ "Grace", 1, "Your dev log is the only one I watch to the end.", "bio" ],
    [ "@kai.builds", 2, "Paid for itself the first afternoon.", "communities" ],
    [ "Noor", 4, "From a team of four — one coffee each.", "newsletter" ],
    [ "Ben", 1, "Keep going!", "direct" ]
  ].freeze

  # The creator's replies, as they appear threaded under each message.
  REPLIES = {
    "Ada" => "Thank you, Ada — more of that coming in 0.9.",
    "Priya" => "Shipping, I promise. Thank you!",
    "Tomás" => "This made my week. Local mode stays free — that's a promise, and the faster review view lands next week."
  }.freeze

  def seed_support(campaign)
    return unless defined?(Support) && defined?(CreatorAccount)

    profile = @user.profile
    profile.update!(display_name: "Level Code", bio: "Building an open-source, AI-native code editor in public.")
    CreatorAccount.create!(user: @user, stripe_account_id: "acct_demo_local", charges_enabled: true,
                           payouts_enabled: true, details_submitted: true, country: "US", default_currency: "usd")
    page = profile.create_support_page!(
      enabled: true, unit_name: "coffee", unit_emoji: "☕", unit_price_cents: 500, currency: "USD",
      headline: "Fuel the next release", thank_you_message: "This goes straight into the next release. Thank you — it means a lot.",
      goal_title: "A proper microphone for the dev log", goal_amount_cents: 20_000
    )
    # Setting a goal stamps "started now"; this demo goal has been running a while.
    page.update_columns(goal_started_at: 30.days.ago)

    bio_link = Link.create!(user: @user, original_url: "#{ENV['DEV_HOST'].to_s.chomp('/')}/@#{profile.handle}", title: "YouTube description")
    @user.plan.api_requests.create!(logable: bio_link)
    insert_clicks(bio_link, humans: 58, bots: 6, referrer: "https://www.youtube.com/", since: 12.days.ago)
    channels = campaign.channels.index_by(&:key)
    fee_bps = PlanEntitlements.support_fee(@user)[:bps]

    SUPPORTERS.each_with_index do |(name, quantity, message, via), i|
      link = via == "bio" ? bio_link : channels[via]&.links&.first
      click = link && link.clicks.where(is_bot: false).order(:id).offset(20 + i).first
      click&.update_columns(uid: "demosupport#{i.to_s.rjust(5, '0')}")
      paid_at = (SUPPORTERS.size - i).days.ago + @random.rand(3600)
      amount = quantity * page.unit_price_cents

      support = Support.create!(
        support_page: page, profile: profile, user: @user, amount_cents: amount, currency: "USD", quantity: quantity,
        platform_fee_cents: SupportPayments.fee_cents(amount, fee_bps),
        supporter_name: name == "Someone" ? nil : name, supporter_email: "#{name.downcase.delete('^a-z')}@example.com",
        message: message, is_private: name == "Someone", status: "paid", paid_at: paid_at,
        stripe_checkout_session_id: "cs_demo_#{i}", click: click, link: link,
        link_campaign_id: link&.link_campaign_id, campaign_channel_id: link&.campaign_channel_id,
        utm: via == "utm" ? { "source" => "podcast" } : {}, referrer: via == "direct" ? nil : link&.original_url && "https://www.youtube.com/"
      )
      next unless click

      Conversion.record_for_click!(click, event_name: "support", value_cents: amount, currency: "USD",
                                          external_id: "support-#{support.id}", source: "support", occurred_at: paid_at)
    end

    REPLIES.each do |name, reply|
      Support.where(user: @user, supporter_name: name).find_each do |support|
        support.update_columns(reply: reply, replied_at: [ support.paid_at + 3.hours, Time.current ].min)
      end
    end
  end

  def weighted(pairs)
    weighted_row(pairs).first
  end

  def weighted_row(rows)
    total = rows.sum(&:last)
    roll = @random.rand(total)
    rows.each do |row|
      roll -= row.last
      return row if roll.negative?
    end
    rows.last
  end
end
