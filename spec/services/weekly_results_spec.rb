require "rails_helper"

RSpec.describe WeeklyResults do
  let(:now) { Time.zone.parse("2026-11-30 14:00") } # a Monday

  describe ".holdout?" do
    it "keeps a fixed tenth of accounts out, the same ones every week" do
      share = (1..20_000).count { |id| described_class.holdout?(id) } / 20_000.0
      expect(share).to be_within(0.01).of(0.10)
      expect(described_class.holdout?(4242)).to eq(described_class.holdout?(4242))
    end
  end

  describe ".report_for" do
    it "reports human clicks against the week before, the best links, QR scans, supporters and the campaign" do
      user = create(:user)
      travel_to(now) do
        best = clicks_for(user, count: 30, days: 5)
        best.update!(title: "Spring menu")
        clicks_for(user, count: 10, days: 5)
        clicks_for(user, count: 20, ago: 8.days, days: 5)
        clicks_for(user, count: 40, days: 5, bot: true)
        Click.where(link_id: best.id).limit(4).update_all(source: "qr")

        report = described_class.report_for(user, now: now)
        # 20 the week before is too small a base for an honest percentage
        expect(report).to include(clicks: 40, clicks_before: 20, change_percent: nil, qr_scans: 4, quiet: false)
        expect(report[:top_links].first).to include(title: "Spring menu", clicks: 30)

        clicks_for(user, count: 40, ago: 8.days, days: 5) # now 60 the week before
        expect(described_class.report_for(user, now: now)[:change_percent]).to eq(-33)
      end
    end

    it "suggests a first link to an account without one" do
      user = create(:user)
      report = described_class.report_for(user, now: now)
      expect(report[:quiet]).to be(true)
      expect(report[:next_step]).to include(label: "Make a link")
    end

    it "suggests sharing when links get no clicks, and a plan when the Free limit is close" do
      quiet = create(:user)
      clicks_for(quiet, count: 0)
      expect(described_class.report_for(quiet, now: now)[:next_step][:label]).to eq("Open your links")

      busy = create(:user)
      clicks_for(busy, count: 12, days: 3)
      link = busy.links.first
      rows = Array.new(45) { { plan_id: busy.plan.id, logable_type: "Link", logable_id: link.id, created_at: 2.days.ago, updated_at: 2.days.ago } }
      ApiRequest.insert_all(rows)
      expect(described_class.report_for(busy)[:next_step]).to include(label: "See plans", text: a_string_including("45 of your 50 links"))
    end
  end

  describe ".send_all!" do
    before do
      allow(described_class).to receive(:holdout?).and_return(false)
      ActionMailer::Base.deliveries.clear
    end

    def deliveries_to(user) = ActionMailer::Base.deliveries.select { |mail| mail.to == [ user.email ] }

    it "writes to accounts with links, once a week, and never to the holdout or to anyone who turned it off" do
      active = create(:user)
      clicks_for(active, count: 5, days: 2)
      off = create(:user, email_preferences: { "weekly_results" => false })
      clicks_for(off, count: 5, days: 2)
      held = create(:user)
      clicks_for(held, count: 5, days: 2)
      allow(described_class).to receive(:holdout?) { |u| u.respond_to?(:id) ? u.id == held.id : u == held.id }
      nothing = create(:user)
      ActionMailer::Base.deliveries.clear

      sent = described_class.send_all!
      expect(sent).to include(active.id)
      expect(sent).not_to include(off.id, held.id, nothing.id)
      expect(deliveries_to(active).size).to eq(1)

      expect(described_class.send_all!).not_to include(active.id) # not twice in one week
    end

    it "writes to a quiet account at most every four weeks" do
      quiet = create(:user)
      clicks_for(quiet, count: 0)
      ActionMailer::Base.deliveries.clear

      expect(described_class.send_all!(now: now)).to include(quiet.id)
      expect(described_class.send_all!(now: now + 7.days)).not_to include(quiet.id)
      expect(described_class.send_all!(now: now + 29.days)).to include(quiet.id)
    end
  end

  describe ".experiment" do
    it "says it is too early while the groups are small" do
      paying_customer(plan: "creator")
      result = described_class.experiment
      expect(result[:verdict]).to eq("Too early to tell — the groups are still small.")
      expect(result[:treated][:customers] + result[:holdout][:customers]).to eq(1)
    end

    it "computes a two-sided p-value for the difference in cancellation rates" do
      p_same = described_class.two_proportion_p({ customers: 500, churned: 25 }, { customers: 500, churned: 25 })
      p_gap = described_class.two_proportion_p({ customers: 900, churned: 36 }, { customers: 100, churned: 12 })
      expect(p_same).to be_within(0.001).of(1.0)
      expect(p_gap).to be < 0.01
    end
  end

  describe "unsubscribe tokens" do
    it "round-trips, cannot be forged, and fits in a URL path" do
      user = create(:user)
      token = described_class.unsubscribe_token(user)
      expect(token).not_to include("/")
      expect(described_class.user_for_token(token)).to eq(user)
      expect(described_class.user_for_token("#{token}x")).to be_nil
    end
  end
end
