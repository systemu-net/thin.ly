require "rails_helper"

RSpec.describe TodayBrief do
  let(:now) { Time.zone.parse("2026-11-26 09:00") }

  def brief(user) = described_class.for(user, now: now)

  # `count` human clicks on `link` on `day` (bots via bot: true).
  def clicks_on(link, day, count, bot: false)
    rows = Array.new(count) { |i| { link_id: link.id, is_bot: bot, created_at: day.to_time + 10.hours + i.minutes, updated_at: Time.current } }
    Click.insert_all(rows) if rows.any?
  end

  it "starts a brand-new account with its first steps as today's plan" do
    user = create(:user)
    result = brief(user)

    expect(result[:summary]).to start_with("A quiet start")
    expect(result[:plan].map { |task| task[:key] }).to start_with("first_link", "first_click")
    expect(result[:plan].first).to include(title: "Make your first short link", cta: "Make a link", url: "/", kind: "setup")
    expect(result[:daily_clicks].size).to eq(7)
  end

  it "sums up yesterday honestly and suggests sharing the best link again" do
    user = create(:user)
    travel_to(now) do
      menu = user.links.create!(original_url: "https://tacos.example.com/menu", title: "Taco menu")
      clicks_on(menu, Date.new(2026, 11, 25), 30)
      clicks_on(menu, Date.new(2026, 11, 24), 24)
      clicks_on(menu, Date.new(2026, 11, 25), 50, bot: true)

      result = brief(user)
      expect(result[:summary]).to eq("30 people clicked your links yesterday (up 25% on the day before).")
      expect(result[:numbers].first).to include(label: "Clicks yesterday", value: "30", change: { direction: "up", text: "+25% vs the day before" })
      expect(result[:best_links].first).to include(title: "Taco menu", clicks_yesterday: 30, clicks_7d: 54)
      share = result[:plan].find { |task| task[:key] == "best_link" }
      expect(share).to include(title: "Share “Taco menu” again", cta: "Copy link", copy: menu.shortened_url)
    end
  end

  it "says 'up from 8' instead of a percentage from a tiny base" do
    user = create(:user)
    travel_to(now) do
      link = user.links.create!(original_url: "https://example.com/a")
      clicks_on(link, Date.new(2026, 11, 25), 12)
      clicks_on(link, Date.new(2026, 11, 24), 8)
      expect(brief(user)[:summary]).to eq("12 people clicked your links yesterday (up from 8 the day before).")
    end
  end

  it "puts money first: a failing card, supporters waiting for thanks, a plan close to its limit" do
    user = paying_customer(plan: "creator", status: "past_due")
    # Times from the brief's own clock (`now`), not the real one: by the real
    # clock "2 days ago" fell after `now` from 28 November, outside the brief's
    # 30 days.
    user.thinly_subscription.update_columns(past_due_since: now - 1.day, dunning: { "amount_cents" => 900 })
    page = make_creator_ready(user)
    create_pending_support(page, amount_cents: 500).update_columns(status: "paid", paid_at: now - 2.days)

    keys = brief(user)[:plan].map { |task| task[:key] }
    expect(keys.first).to eq("billing_card")
    expect(keys).to include("supporters_reply")
    expect(brief(user)[:plan].first).to include(why: "Your $9 payment didn't go through. Nothing has stopped yet.", url: "/settings/billing?fix=card")
  end

  it "shows the sales team who to call today" do
    rep = create(:user, role: "sales")
    at_risk = paying_customer(plan: "business", status: "past_due")
    at_risk.update_columns(last_seen_at: 1.day.ago)

    task = brief(rep)[:plan].first
    expect(task).to include(key: "sales_save", title: "Reach 1 paying customer at risk", url: "/sales")
  end

  it "never lists more than seven things" do
    user = create(:user)
    expect(brief(user)[:plan].size).to be <= 7
  end

  it "is served at GET /api/v1/today" do
    user = create(:user)
    session = ActionDispatch::Integration::Session.new(Rails.application)
    token = Warden::JWTAuth::UserEncoder.new.call(user, :user, nil).first
    session.get "/api/v1/today", headers: { "Authorization" => "Bearer #{token}" }
    expect(session.response.status).to eq(200)
    expect(JSON.parse(session.response.body).keys).to include("summary", "numbers", "plan", "best_links", "usage")
  end
end
