require "rails_helper"

RSpec.describe LinksOverview do
  let(:now) { Time.zone.parse("2026-11-26 09:00") }
  let(:user) { create(:user) }
  let(:overview) { described_class.new(user, now: now) }

  # `count` clicks on `link` on `day` from 10:00, a minute apart (bots via bot: true).
  def clicks_on(link, day, count, bot: false)
    rows = Array.new(count) { |i| { link_id: link.id, is_bot: bot, created_at: day.in_time_zone + 10.hours + i.minutes, updated_at: now } }
    Click.insert_all(rows) if rows.any?
  end

  def link(**attributes)
    user.links.create!({ original_url: "https://example.com/#{SecureRandom.hex(3)}" }.merge(attributes))
  end

  describe "#for_links" do
    it "counts people this week against last week, day by day, leaving bots out" do
      menu = link(title: "Spring menu")
      clicks_on(menu, Date.new(2026, 11, 24), 12)
      clicks_on(menu, Date.new(2026, 11, 25), 8)
      clicks_on(menu, Date.new(2026, 11, 25), 50, bot: true)
      clicks_on(menu, Date.new(2026, 11, 16), 10)

      week = overview.for_links([ menu ])[menu.id]

      expect(week).to include(
        people_7d: 20,
        people_prior_7d: 10,
        change: { direction: "up", text: "up from 10 last week" },
        daily_people: [ 0, 0, 0, 0, 12, 8, 0 ],
        results: nil,
        campaign: nil,
        attention: []
      )
      expect(Time.zone.parse(week[:last_clicked_at])).to eq(Time.zone.parse("2026-11-25 10:07"))
    end

    it "shows what a campaign link brought in, with its campaign and channel" do
      campaign = launch_campaign(user)
      channel_link = campaign.channels.first.links.first
      click = Click.create!(link: channel_link, is_bot: false, uid: "click-uid-0101")
      Conversion.record_for_click!(click, event_name: "purchase", value_cents: 4_900, external_id: "o-1")
      Conversion.record_for_click!(click, event_name: "purchase", value_cents: 2_500, external_id: "o-2")

      week = described_class.new(user).for_links([ channel_link ])[channel_link.id]

      expect(week[:results]).to eq(count: 2, value_cents: 7_400, currency: "USD")
      expect(week[:campaign]).to include(id: campaign.id, name: campaign.name, guided: true)
      expect(week[:channel]).to include(name: campaign.channels.first.name)
    end
  end

  describe "needs a look" do
    it "names what needs a look, and the filter finds the same links" do
      ending = link(title: "Ends soon", expires_at: now + 2.days)
      paused = link(title: "Paused, no backup", state: "paused")
      clicks_on(paused, Date.new(2026, 11, 10), 5)
      covered = link(title: "Paused with a backup page", state: "paused", paused_redirect_url: "https://example.com/soon")
      clicks_on(covered, Date.new(2026, 11, 10), 5)
      forgotten = link(title: "Paused long ago", state: "paused")
      clicks_on(forgotten, Date.new(2026, 9, 1), 5)
      capped = link(title: "Almost at its limit", click_cap: 100)
      capped.update_columns(clicks_count: 85)
      unsafe = link(title: "Flagged")
      unsafe.update_columns(is_safe: false)
      healthy = link(title: "Fine")

      travel_to(now) do
        weeks = overview.for_links([ ending, paused, covered, forgotten, capped, unsafe, healthy ])
        expect(weeks[ending.id][:attention]).to eq([ { key: "ends_soon", text: "Ends in 2 days" } ])
        expect(weeks[paused.id][:attention]).to eq([ { key: "dead_end", text: "Paused with no backup page — 5 people used it in the last 30 days" } ])
        expect(weeks[capped.id][:attention]).to eq([ { key: "near_cap", text: "Used 85 of its 100-click limit" } ])
        expect(weeks[unsafe.id][:attention].map { |r| r[:key] }).to eq([ "unsafe" ])
        expect([ covered, forgotten, healthy ].map { |l| weeks[l.id][:attention] }).to all(be_empty)

        flagged = described_class.needing_attention(user.links, now: now)
        expect(flagged).to contain_exactly(ending, paused, capped, unsafe)
        expect(overview.summary[:attention]).to eq(
          count: 4, reasons: { "unsafe" => 1, "ends_soon" => 1, "near_cap" => 1, "dead_end" => 1 }
        )
      end
    end

    it "counts an ended link that people still used, unless it sends them somewhere" do
      ended = link(title: "Ended", expires_at: now - 1.day)
      clicks_on(ended, Date.new(2026, 11, 20), 3)
      rescued = link(title: "Ended with a backup page", expires_at: now - 1.day, expired_redirect_url: "https://example.com/next")
      clicks_on(rescued, Date.new(2026, 11, 20), 3)

      travel_to(now) do
        expect(overview.for_links([ ended ])[ended.id][:attention].first[:text]).to eq("Ended with no backup page — 3 people used it in the last 30 days")
        expect(described_class.needing_attention(user.links, now: now)).to contain_exactly(ended)
      end
    end
  end

  describe "#summary" do
    it "sums up the week: people, the best link and the campaigns that hold links" do
      menu = link(title: "Spring menu")
      flyer = link(title: "Flyer")
      clicks_on(menu, Date.new(2026, 11, 24), 30)
      clicks_on(flyer, Date.new(2026, 11, 25), 6)
      clicks_on(menu, Date.new(2026, 11, 15), 24)
      campaign = create(:link_campaign, user: user, name: "Spring launch")
      flyer.update!(link_campaign: campaign)

      summary = overview.summary

      expect(summary).to include(people_7d: 36, people_prior_7d: 24, change: { direction: "up", text: "+50% vs last week" })
      expect(summary[:best_link]).to eq(lookup_code: menu.lookup_code, title: "Spring menu", people_7d: 30)
      expect(summary[:campaigns]).to eq([ { id: campaign.id, name: "Spring launch", color: campaign.accent_color, guided: false, links: 1 } ])
      expect(summary[:results_7d]).to eq(count: 0, value_cents: 0, currency: "USD")
      expect(summary[:tracking]).to be(false)
    end
  end

  describe ".order_by_people" do
    it "puts the link most people used this week first" do
      quiet = link(title: "Quiet")
      busy = link(title: "Busy")
      clicks_on(busy, Date.new(2026, 11, 25), 4)
      clicks_on(quiet, Date.new(2026, 11, 25), 1)
      clicks_on(quiet, Date.new(2026, 11, 25), 9, bot: true)

      expect(described_class.order_by_people(user.links, now: now).to_a.first(2)).to eq([ busy, quiet ])
      expect(described_class.order_by_people(user.links, direction: "asc", now: now).to_a.last).to eq(busy)
    end
  end
end
