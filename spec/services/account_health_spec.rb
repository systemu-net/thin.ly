require "rails_helper"

RSpec.describe AccountHealth do
  def list
    described_class.save_list(now: Time.current)
  end

  def row_for(user)
    list.find { |row| row[:user_id] == user.id }
  end

  it "puts a scheduled cancellation at the top with the date and a draft that offers a pause" do
    leaving = paying_customer(plan: "influencer")
    leaving.thinly_subscription.update_columns(cancel_at_period_end: true, current_period_end: Time.zone.parse("2026-12-12 12:00"))
    leaving.update_columns(last_seen_at: 1.day.ago)
    clicks_for(leaving, count: 40, days: 10)

    row = row_for(leaving)
    expect(row).to include(risk: "high", plan: "influencer", mrr_cents: 2_900, cancels_on: "2026-12-12")
    expect(row[:reasons].map { |reason| reason[:text] }).to include("Cancels on Dec 12")
    expect(row[:action]).to match(/pause/)
    expect(row[:message]).to include("December 12").and include("pause it for up to three months").and include("40 clicks")
  end

  it "flags a failing card" do
    failing = paying_customer(plan: "creator", status: "past_due")
    failing.update_columns(last_seen_at: 2.days.ago)

    row = row_for(failing)
    expect(row[:reasons]).to include(code: "payment_failing", text: "Card payment failing")
    expect(row[:message]).to include("didn't go through").and include("/settings")
  end

  it "flags a customer who stopped coming back, using their newest link until a sign-in is recorded" do
    quiet = paying_customer(plan: "creator")
    link = clicks_for(quiet, count: 0)
    link.update_columns(created_at: 35.days.ago)
    quiet.update_columns(created_at: 90.days.ago, last_seen_at: nil)

    expect(row_for(quiet)[:reasons]).to include(code: "long_inactive", text: "Not seen for 35 days")
  end

  it "flags clicks falling by half or more" do
    fading = paying_customer(plan: "business")
    fading.update_columns(last_seen_at: 1.day.ago)
    clicks_for(fading, count: 60, ago: 15.days, days: 10)
    clicks_for(fading, count: 12, days: 10)

    row = row_for(fading)
    expect(row[:reasons]).to include(code: "clicks_dropped", text: "Clicks down 80% vs the two weeks before")
    expect(row).to include(clicks_14d: 12, clicks_prior_14d: 60)
  end

  it "says plainly when clicks stopped altogether" do
    stopped = paying_customer(plan: "creator")
    stopped.update_columns(last_seen_at: 1.day.ago)
    clicks_for(stopped, count: 25, ago: 15.days, days: 10)

    expect(row_for(stopped)[:reasons]).to include(code: "clicks_dropped", text: "No clicks in 2 weeks, after 25 the 2 weeks before")
  end

  it "does not count bot clicks" do
    bots = paying_customer(plan: "creator")
    bots.update_columns(last_seen_at: 1.day.ago)
    clicks_for(bots, count: 50, days: 5, bot: true)

    expect(row_for(bots)[:reasons].map { |reason| reason[:code] }).to eq([ "no_clicks" ])
  end

  it "leaves healthy customers, free accounts and cancelled ones off the list" do
    healthy = paying_customer(plan: "creator")
    healthy.update_columns(last_seen_at: 1.hour.ago)
    clicks_for(healthy, count: 30, days: 14)
    free = create(:user, last_seen_at: 60.days.ago)
    gone = paying_customer(plan: "creator")
    RevenueLedger.apply!(gone.thinly_subscription, mrr_cents: 0, status: "canceled")

    ids = list.map { |row| row[:user_id] }
    expect(ids).not_to include(healthy.id, free.id, gone.id)
  end

  it "orders by risk, then by what the customer pays" do
    small = paying_customer(plan: "creator", status: "past_due")
    big = paying_customer(plan: "business", status: "past_due")
    [ small, big ].each { |user| user.update_columns(last_seen_at: 1.day.ago) }

    expect(list.map { |row| row[:user_id] }.first(2)).to eq([ big.id, small.id ])
  end
end
