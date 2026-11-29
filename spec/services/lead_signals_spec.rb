require "rails_helper"

RSpec.describe LeadSignals do
  def leads(reps: {})
    described_class.leads(now: Time.current, reps: reps)
  end

  # `count` links made this month, as the 30-day quota counts them.
  def use_links(user, count)
    link = user.links.create!(original_url: "https://example.com/quota")
    rows = Array.new(count) do
      { plan_id: user.plan.id, logable_type: "Link", logable_id: link.id, created_at: 2.days.ago, updated_at: 2.days.ago }
    end
    ApiRequest.insert_all(rows)
  end

  it "pitches Creator, annual, to a free account at its link limit" do
    busy = create(:user)
    use_links(busy, 50)

    lead = leads.find { |row| row[:user_id] == busy.id }
    expect(lead[:signals]).to include(code: "limit_hit", text: "Hit the 50-link monthly limit")
    expect(lead[:pitch]).to include(plan: "creator", interval: "year")
    expect(lead[:pitch][:offer]).to include("$84 a year")
    expect(lead[:message]).to include("your plan stops at 50")
  end

  it "shows a creator what the Free plan's Support fee cost them, and the tier that pays for itself" do
    creator = create(:user)
    page = make_creator_ready(creator)
    3.times do |i|
      create_pending_support(page, amount_cents: 20_000)
        .update_columns(status: "paid", paid_at: (i + 1).days.ago, platform_fee_cents: 1_000)
    end

    lead = leads.find { |row| row[:user_id] == creator.id }
    expect(lead[:signals]).to include(code: "support", text: "Earned $600 from supporters, paid $30 in fees")
    expect(lead[:pitch]).to include(plan: "creator")
    expect(lead[:pitch][:offer]).to include("drops to 3%").and include("$12")
  end

  it "credits the rep whose link brought the account in" do
    referred = create(:user, signup_attribution: { "source" => "ref", "params" => { "ref" => "maria" } })
    use_links(referred, 45)

    lead = leads(reps: { "maria" => true }).find { |row| row[:user_id] == referred.id }
    expect(lead[:owner]).to eq("@maria")
    expect(lead[:signals].map { |signal| signal[:code] }).to include("limit_near", "rep")
  end

  it "ignores paying customers and accounts with no thin.ly activity" do
    payer = paying_customer(plan: "creator")
    use_links(payer, 60)
    idle = create(:user, last_seen_at: 1.hour.ago)

    ids = leads.map { |row| row[:user_id] }
    expect(ids).not_to include(payer.id, idle.id)
  end
end
