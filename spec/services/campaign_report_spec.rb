require "rails_helper"

RSpec.describe CampaignReport do
  let(:user) { create(:user) }
  let(:campaign) { launch_campaign(user) }
  let(:channels) { campaign.channels.index_by(&:key) }
  let(:reddit) { channels.fetch("reddit_ads") }
  let(:reddit_link) { reddit.links.first }

  def report = described_class.call(campaign.reload)
  def row(key) = report[:channels].find { |c| c[:key] == key }
  def insight(key) = report[:insights].find { |i| i[:key].to_s.start_with?(key) }

  it "starts every paid channel as not launched and says what to do first" do
    expect(report[:channels].map { |c| c[:verdict][:key] }.uniq).to eq([ "not_started" ])
    expect(report[:pacing][:status]).to eq("not_started")
    expect(report[:insights].first).to include(key: "launch_first", tone: "action", action: "open_kit")
  end

  it "counts people, not bots" do
    add_clicks(reddit_link, humans: 12, bots: 30)

    expect(row("reddit_ads")).to include(visitors: 12, bots: 30, clicks: 42)
    expect(report[:totals]).to include(visitors: 12, bots: 30, unique_visitors: 12)
    expect(row("reddit_ads")[:bot_share]).to be_within(0.001).of(0.714)
  end

  it "warns when a channel is mostly bots" do
    add_clicks(reddit_link, humans: 10, bots: 20)

    expect(insight("bots_")).to include(tone: "warn", channel_id: reddit.id)
  end

  describe "spend" do
    before { reddit.update!(status: "live", launched_at: 3.days.ago) }

    it "estimates from the daily budget until real spend is logged, and says so" do
      daily = reddit.budget_cents / 14.0

      expect(row("reddit_ads")).to include(spend_source: "estimated", spend_cents: (daily * 4).round)
      expect(insight("confirm_spend_")).to include(action: "log_spend", channel_id: reddit.id)
    end

    it "uses logged spend as soon as there is any" do
      reddit.spends.create!(link_campaign: campaign, amount_cents: 4_200, spent_on: Date.current)

      expect(row("reddit_ads")).to include(spend_source: "logged", spend_cents: 4_200)
      expect(insight("confirm_spend_")).to be_nil
      expect(report[:spends].first).to include(amount_cents: 4_200, channel_name: "Reddit Ads")
    end

    it "never estimates more than the channel's budget" do
      reddit.update!(launched_at: 60.days.ago)

      expect(row("reddit_ads")[:spend_cents]).to eq(reddit.budget_cents)
    end
  end

  describe "verdicts" do
    before { reddit.update!(status: "live", launched_at: 2.days.ago) }

    it "withholds judgement while the numbers are thin" do
      reddit.spends.create!(link_campaign: campaign, amount_cents: 500, spent_on: Date.current)
      add_clicks(reddit_link, humans: 4)

      expect(row("reddit_ads")[:verdict]).to include(key: "learning")
    end

    it "calls a cheap channel working" do
      reddit.spends.create!(link_campaign: campaign, amount_cents: 6_000, spent_on: Date.current)
      add_clicks(reddit_link, humans: 100)

      expect(row("reddit_ads")).to include(cost_per_visitor_cents: 60)
      expect(row("reddit_ads")[:verdict]).to include(key: "working")
    end

    it "calls an expensive channel what it is" do
      reddit.spends.create!(link_campaign: campaign, amount_cents: 15_000, spent_on: Date.current)
      add_clicks(reddit_link, humans: 20)

      expect(row("reddit_ads")).to include(cost_per_visitor_cents: 750)
      expect(row("reddit_ads")[:verdict]).to include(key: "cut")
    end

    it "says cut when money is going out and nobody is arriving" do
      reddit.spends.create!(link_campaign: campaign, amount_cents: reddit.budget_cents / 2, spent_on: Date.current)

      expect(row("reddit_ads")[:verdict]).to include(key: "cut")
      expect(row("reddit_ads")[:verdict][:reason]).to include("no real visitors")
    end

    it "credits free channels for whatever they bring" do
      social = channels.fetch("organic_social")
      social.update!(status: "live")
      add_clicks(social.links.first, humans: 7)

      expect(row("organic_social")[:verdict]).to include(key: "working")
      expect(row("organic_social")[:cost_per_visitor_cents]).to be_nil
    end
  end

  it "recommends moving money from the expensive channel to the cheap one" do
    x = channels.fetch("x_ads")
    [ [ reddit, 5_000, 100 ], [ x, 6_000, 20 ] ].each do |channel, cents, visitors|
      channel.update!(status: "live", launched_at: 2.days.ago)
      channel.spends.create!(link_campaign: campaign, amount_cents: cents, spent_on: Date.current)
      add_clicks(channel.links.first, humans: visitors)
    end

    shift = insight("shift_")
    expect(shift[:title]).to eq("Move budget from X Ads to Reddit Ads")
    expect(shift[:body]).to include("$0.50").and include("$3").and include("real visitor")
    expect(insight("release_reserve")[:title]).to include("Reddit Ads")
    expect(insight("win_")).to include(title: "Reddit Ads is your best buy", channel_id: reddit.id)
  end

  it "compares channels on cost per conversion once both have produced some" do
    x = channels.fetch("x_ads")
    # Reddit is far cheaper per visitor, but X converts so much better that it
    # is the cheaper way to buy a signup.
    [ [ reddit, 5_000, 100, 3 ], [ x, 6_000, 20, 12 ] ].each do |channel, cents, visitors, signups|
      channel.update!(status: "live", launched_at: 2.days.ago)
      channel.spends.create!(link_campaign: campaign, amount_cents: cents, spent_on: Date.current)
      add_clicks(channel.links.first, humans: visitors)
      channel.links.first.clicks.limit(signups).each_with_index do |click, i|
        click.update!(uid: "cmp#{channel.id}x#{i.to_s.rjust(6, '0')}")
        Conversion.record_for_click!(click, event_name: "signup")
      end
    end

    expect(insight("release_reserve")[:title]).to include("X Ads")
    expect(insight("release_reserve")[:body]).to include("per signup")
    expect(insight("shift_")[:title]).to eq("Move budget from Reddit Ads to X Ads")
    # The verdicts agree with the advice: the pricey click that converts wins.
    expect(row("x_ads")[:verdict]).to include(key: "working")
    expect(row("x_ads")[:verdict][:reason]).to include("$5 per signup")
    expect(row("reddit_ads")[:verdict]).to include(key: "cut")
    expect(insight("win_")).to include(channel_id: x.id)
  end

  it "attributes conversions to the channel that earned them" do
    reddit.update!(status: "live", launched_at: 1.day.ago)
    reddit.spends.create!(link_campaign: campaign, amount_cents: 6_000, spent_on: Date.current)
    add_clicks(reddit_link, humans: 30)
    click = reddit_link.clicks.first
    click.update!(uid: "abcdefgh1234")
    Conversion.record_for_click!(click, event_name: "signup", value_cents: 2_900)
    Conversion.record_for_click!(reddit_link.clicks.second, event_name: "signup")

    expect(row("reddit_ads")).to include(conversions: 2, conversion_value_cents: 2_900, cost_per_conversion_cents: 3_000)
    expect(report[:totals]).to include(conversions: 2, return_on_spend: 0.48)
    expect(report[:goal_progress][:secondary]).to include(metric: "conversions", current: 2)
    expect(report[:plan][:services].find { |s| s["key"] == "conversions" }["state"]).to eq("active")
  end

  it "nudges towards conversion tracking once visitors arrive without any" do
    reddit.update!(status: "live", launched_at: 1.day.ago)
    add_clicks(reddit_link, humans: 12)

    expect(insight("install_tracking")).to include(action: "install_tracking")
  end

  it "flags spending ahead of the calendar" do
    reddit.update!(status: "live", launched_at: Time.current)
    reddit.spends.create!(link_campaign: campaign, amount_cents: 17_500, spent_on: Date.current)

    expect(report[:pacing]).to include(status: "ahead")
    expect(insight("pacing_ahead")).to be_present
  end

  it "shows links that are in the campaign but in no channel, so totals add up" do
    stray = create(:link, user: user, link_campaign: campaign)
    add_clicks(stray, humans: 3)

    expect(row("unassigned")).to include(visitors: 3, name: "Other links")
    expect(report[:totals][:visitors]).to eq(3)
  end

  it "returns a day-by-day series that includes today" do
    add_clicks(reddit_link, humans: 2, bots: 1)
    reddit.spends.create!(link_campaign: campaign, amount_cents: 1_000, spent_on: Date.current)

    expect(report[:timeline].last).to include(date: Date.current.iso8601, visitors: 2, bots: 1, spend_cents: 1_000)
  end

  describe ".cards" do
    it "summarises many campaigns without loading each report" do
      reddit.update!(status: "live", launched_at: Time.current)
      reddit.spends.create!(link_campaign: campaign, amount_cents: 2_500, spent_on: Date.current)
      add_clicks(reddit_link, humans: 9, bots: 4)

      card = described_class.cards([ campaign.reload ])[campaign.id]
      expect(card).to include(visitors: 9, spend_cents: 2_500, spend_estimated: false, channels_live: 1, channels_total: campaign.channels.size)
    end
  end

  # A creator's campaign: its conversions are the supports and memberships
  # people paid on the creator's own thin.ly page.
  describe "a Supporters campaign" do
    let(:handle) { "maria" }
    let(:campaign) do
      launch_campaign(user, goal: "supporters", destination_url: "https://thin.ly/@#{handle}", audience: "creators",
                            brand_name: "Maria Lopez", offer: "Hand-thrown ceramics")
    end
    let(:meta) { channels.fetch("meta_ads") }
    let(:meta_link) { meta.links.first }

    before do
      enable_support_payments
      stub_const("ENV", ENV.to_h.merge("DEV_HOST" => "https://thin.ly", "SUPPORT_APP_HOST" => nil, "PROFILE_HOST" => nil))
      user.profile.update!(handle: handle)
    end

    # One paid support and one paying member through `link`, plus a "signup"
    # someone reported through the pixel on a third click.
    def add_supporters(link, page)
      add_clicks(link, humans: 40)
      first, second, third = link.clicks.order(:id).first(3)
      third.update!(uid: "pixelclick0001")

      create_paid_support(page, amount_cents: 1_500, click: first, link: link, link_campaign: campaign, campaign_channel: meta)
      profile = user.profile
      membership = create_membership(profile, tier: create_tier(profile), click: second, link: link)
      membership.record_payment!(Stripe::Invoice.construct_from(invoice_payload(membership, id: "in_1", amount_paid: 500)))
      Conversion.record_for_click!(third, event_name: "signup", source: "pixel")
    end

    it "counts each support and each member as a supporter, and nothing else" do
      page = make_creator_ready(user)
      meta.update!(status: "live", launched_at: 1.day.ago)
      meta.spends.create!(link_campaign: campaign, amount_cents: 2_000, spent_on: Date.current)
      add_supporters(meta_link, page)

      expect(row("meta_ads")).to include(visitors: 40, conversions: 2, conversion_value_cents: 2_000, cost_per_conversion_cents: 1_000)
      expect(report[:totals]).to include(conversions: 2, conversion_value_cents: 2_000, return_on_spend: 1.0)
      expect(report[:timeline].last).to include(date: Date.current.iso8601, conversions: 2)
      expect(described_class.cards([ campaign.reload ])[campaign.id]).to include(conversions: 2)
      expect(report[:goal_progress][:secondary]).to include(label: "Supporters", current: 2)
    end

    it "talks about supporters, with nothing to install" do
      page = make_creator_ready(user)
      meta.update!(status: "live", launched_at: 1.day.ago)
      meta.spends.create!(link_campaign: campaign, amount_cents: 2_000, spent_on: Date.current)
      add_supporters(meta_link, page)

      expect(report[:campaign]).to include(goal: "supporters", goal_label: "Supporters", conversion_label: "supporters")
      expect(insight("win_")[:body]).to include("$10 per supporter")
      expect(report[:tracking]).to include(automatic: true, conversions_seen: true)
      expect(report[:tracking][:event_example]).to include(%(event: "support"))
      expect(report[:plan][:services].find { |s| s["key"] == "conversions" }["state"]).to eq("active")
      expect(report[:plan][:services].find { |s| s["key"] == "landing" }["state"]).to eq("included")
      expect(insight("install_tracking")).to be_nil
      expect(insight("support_off")).to be_nil
    end

    it "never asks for a snippet while visitors arrive and nobody has paid yet" do
      make_creator_ready(user)
      meta.update!(status: "live", launched_at: 1.day.ago)
      add_clicks(meta_link, humans: 12)

      expect(insight("install_tracking")).to be_nil
    end

    it "says first of all when the page can't take a payment yet" do
      expect(report[:insights].first).to include(key: "support_off", tone: "action", action: "setup_support")
      expect(report[:insights].first[:title]).to eq("Your page can't take support yet")

      make_creator_ready(user)
      expect(insight("support_off")).to be_nil
    end

    it "counts what the customer reports when it sends people to a page of their own" do
      elsewhere = launch_campaign(user, goal: "supporters", destination_url: "https://maria-ceramics.example", audience: "creators")
      link = elsewhere.channels.find_by!(key: "meta_ads").links.first
      add_clicks(link, humans: 12)
      click = link.clicks.first
      click.update!(uid: "ownsiteclick01")
      Conversion.record_for_click!(click, event_name: "support", value_cents: 900, source: "pixel")
      Conversion.record_for_click!(click, event_name: "newsletter", source: "pixel")

      result = described_class.call(elsewhere.reload)
      expect(result[:totals]).to include(conversions: 1, conversion_value_cents: 900)
      expect(result[:tracking]).to include(automatic: false)
      expect(result[:insights].map { |i| i[:key] }).not_to include("support_off")
    end
  end
end
