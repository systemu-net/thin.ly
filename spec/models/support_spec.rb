# == Schema Information
#
# Table name: supports
#
#  id                         :bigint           not null, primary key
#  amount_cents               :bigint           not null
#  creator_notified_at        :datetime
#  currency                   :string           default("USD"), not null
#  hidden                     :boolean          default(FALSE), not null
#  is_private                 :boolean          default(FALSE), not null
#  message                    :text
#  paid_at                    :datetime
#  platform_fee_cents         :bigint           default(0), not null
#  quantity                   :integer          default(1), not null
#  referrer                   :string
#  replied_at                 :datetime
#  reply                      :text
#  status                     :string           default("pending"), not null
#  supporter_email            :string
#  supporter_name             :string
#  utm                        :jsonb            not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  campaign_channel_id        :bigint
#  click_id                   :bigint
#  link_campaign_id           :bigint
#  link_id                    :bigint
#  post_id                    :bigint
#  profile_id                 :bigint           not null
#  stripe_checkout_session_id :string
#  stripe_payment_intent_id   :string
#  support_page_id            :bigint           not null
#  supporter_user_id          :bigint
#  user_id                    :bigint           not null
#
# Indexes
#
#  index_supports_on_campaign_channel_id             (campaign_channel_id)
#  index_supports_on_click_id                        (click_id)
#  index_supports_on_link_campaign_id                (link_campaign_id)
#  index_supports_on_link_id                         (link_id)
#  index_supports_on_lower_supporter_email           (lower((supporter_email)::text))
#  index_supports_on_post_id                         (post_id)
#  index_supports_on_profile_id                      (profile_id)
#  index_supports_on_stripe_checkout_session_id      (stripe_checkout_session_id) UNIQUE WHERE (stripe_checkout_session_id IS NOT NULL)
#  index_supports_on_stripe_payment_intent_id        (stripe_payment_intent_id)
#  index_supports_on_support_page_id                 (support_page_id)
#  index_supports_on_supporter_user_id               (supporter_user_id)
#  index_supports_on_user_id_and_status_and_paid_at  (user_id,status,paid_at)
#
# Foreign Keys
#
#  fk_rails_...  (campaign_channel_id => campaign_channels.id) ON DELETE => nullify
#  fk_rails_...  (click_id => clicks.id) ON DELETE => nullify
#  fk_rails_...  (link_campaign_id => link_campaigns.id) ON DELETE => nullify
#  fk_rails_...  (link_id => links.id) ON DELETE => nullify
#  fk_rails_...  (post_id => posts.id) ON DELETE => nullify
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#  fk_rails_...  (support_page_id => support_pages.id) ON DELETE => cascade
#  fk_rails_...  (supporter_user_id => users.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id)
#
require "rails_helper"

RSpec.describe "thin.ly Support models", type: :model do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:page) { make_creator_ready(user, handle: "alexrivera") }

  describe SupportPage do
    it "starts as a five-dollar coffee, switched off" do
      fresh = create(:user).profile.create_support_page!

      expect(fresh).to have_attributes(
        enabled: false, unit_name: "coffee", unit_emoji: "☕", unit_price_cents: 500, currency: "USD",
        suggested_quantities: [ 1, 3, 5 ], allow_custom_amount: true, show_supporters: true
      )
    end

    it "keeps the unit price within sane bounds" do
      expect(page.tap { |p| p.unit_price_cents = 99 }).not_to be_valid
      expect(page.tap { |p| p.unit_price_cents = 50_001 }).not_to be_valid
      expect(page.tap { |p| p.unit_price_cents = 100 }).to be_valid
    end

    it "offers one to four whole-number choices" do
      expect(page.tap { |p| p.suggested_quantities = [] }).not_to be_valid
      expect(page.tap { |p| p.suggested_quantities = [ 1, 2, 3, 4, 5 ] }).not_to be_valid
      expect(page.tap { |p| p.suggested_quantities = [ 1, 0 ] }).not_to be_valid
      expect(page.tap { |p| p.suggested_quantities = [ 1, 101 ] }).not_to be_valid
      expect(page.tap { |p| p.suggested_quantities = [ 2, 2 ] }).not_to be_valid
      expect(page.tap { |p| p.suggested_quantities = %w[1 5 10] }).to be_valid
      expect(page.suggested_quantities).to eq([ 1, 5, 10 ])
    end

    it "only prices in currencies the rest of thin.ly reports in" do
      expect(page.tap { |p| p.currency = "eur" }).to be_valid
      expect(page.tap { |p| p.currency = "BTC" }).not_to be_valid
    end

    it "will not change currency once money has come in, so the total stays one number" do
      create_paid_support(page)

      expect(page.update(currency: "EUR")).to be(false)
      expect(page.errors[:currency].first).to include("cannot change")
    end

    it "caps the text a creator can put on the page" do
      expect(page.tap { |p| p.headline = "x" * 81 }).not_to be_valid
      expect(page.tap { |p| p.unit_name = "x" * 21 }).not_to be_valid
      expect(page.tap { |p| p.thank_you_message = "x" * 501 }).not_to be_valid
      expect(page.tap { |p| p.goal_title = "x" * 81 }).not_to be_valid
    end

    describe "the goal" do
      it "counts only support paid since the goal was set" do
        create_paid_support(page, amount_cents: 2_000)

        page.update!(goal_title: "New microphone", goal_amount_cents: 50_000)
        expect(page.goal_raised_cents).to eq(0)

        create_paid_support(page, amount_cents: 1_500)
        create_pending_support(page, amount_cents: 9_900)
        expect(page.goal_raised_cents).to eq(1_500)
      end

      it "starts again from zero when the goal changes" do
        page.update!(goal_title: "Mic", goal_amount_cents: 50_000)
        create_paid_support(page, amount_cents: 1_500, paid_at: 2.days.ago)

        travel_to(1.day.ago) { page.update!(goal_amount_cents: 80_000) }

        expect(page.goal_raised_cents).to eq(0)
      end

      it "is cleared by removing the amount" do
        page.update!(goal_title: "Mic", goal_amount_cents: 50_000)
        page.update!(goal_amount_cents: 0)

        expect(page).to have_attributes(goal?: false, goal_amount_cents: nil, goal_started_at: nil)
      end

      it "is left alone by unrelated edits" do
        page.update!(goal_title: "Mic", goal_amount_cents: 50_000)
        started = page.goal_started_at

        travel_to(1.hour.from_now) { page.update!(headline: "Fuel the next video") }

        expect(page.goal_started_at).to eq(started)
      end
    end
  end

  describe Support do
    let(:support) { create_pending_support(page) }

    it "accepts a new support only between one and two thousand units of currency" do
      base = { support_page: page, profile: page.profile, user: user, currency: "USD", quantity: 1 }

      expect(described_class.new(base.merge(amount_cents: 99))).not_to be_valid
      expect(described_class.new(base.merge(amount_cents: 200_001))).not_to be_valid
      expect(described_class.new(base.merge(amount_cents: 100))).to be_valid
      expect(described_class.new(base.merge(amount_cents: 200_000))).to be_valid
    end

    describe "#mark_paid!" do
      it "marks the support paid with what Stripe reports" do
        expect(support.mark_paid!(stripe_session_for(support, amount_total: 1_500))).to be(true)

        expect(support.reload).to have_attributes(
          status: "paid", amount_cents: 1_500, supporter_email: "fan@example.com",
          stripe_payment_intent_id: "pi_test_#{support.id}"
        )
        expect(support.paid_at).to be_within(5.seconds).of(Time.current)
      end

      it "does nothing unless Stripe says the money arrived" do
        expect(support.mark_paid!(stripe_session_for(support, payment_status: "unpaid"))).to be(false)
        expect(support.mark_paid!(stripe_session_for(support, payment_status: "no_payment_required"))).to be(false)

        expect(support.reload).to have_attributes(status: "pending", paid_at: nil)
      end

      it "refuses a session that belongs to a different support" do
        other = create_pending_support(page)

        expect(support.mark_paid!(stripe_session_for(other))).to be(false)
        expect(support.mark_paid!(stripe_session_for(support, metadata: { kind: "support", support_id: other.id.to_s }))).to be(false)
        expect(support.mark_paid!(stripe_session_for(support, metadata: {}))).to be(false)

        expect(support.reload.status).to eq("pending")
      end

      it "changes nothing the second time" do
        support.mark_paid!(stripe_session_for(support))
        first_paid_at = support.reload.paid_at

        travel_to(1.hour.from_now) do
          expect(support.mark_paid!(stripe_session_for(support, customer_details: { email: "other@example.com" }))).to be(true)
        end

        expect(support.reload).to have_attributes(paid_at: first_paid_at, supporter_email: "fan@example.com")
      end

      it "never brings a refunded support back" do
        support.mark_paid!(stripe_session_for(support))
        support.update!(status: "refunded")

        expect(support.mark_paid!(stripe_session_for(support))).to be(false)
        expect(support.reload.status).to eq("refunded")
      end

      it "keeps the priced amount when Stripe settled in another currency" do
        support.mark_paid!(stripe_session_for(support, amount_total: 1_390, currency: "eur"))

        expect(support.reload).to have_attributes(status: "paid", amount_cents: 1_500, currency: "USD")
      end

      it "can still settle a checkout that was first reported failed" do
        support.mark_failed!

        expect(support.mark_paid!(stripe_session_for(support))).to be(true)
        expect(support.reload.status).to eq("paid")
      end
    end

    describe "attribution" do
      let(:campaign) { launch_campaign(user) }
      let(:channel) { campaign.channels.find_by!(key: "reddit_ads") }
      let(:link) { channel.links.first }
      let(:click) { Click.create!(link: link, is_bot: false, uid: "SupportClick0001") }

      def attributed(**extra)
        create_pending_support(page, click: click, link: link, link_campaign: campaign, campaign_channel: channel, **extra)
      end

      it "turns a paid support into a conversion on the click that brought the supporter" do
        support = attributed(amount_cents: 2_500)

        expect { support.mark_paid!(stripe_session_for(support)) }.to change(Conversion, :count).by(1)

        expect(Conversion.last).to have_attributes(
          click_id: click.id, link_id: link.id, link_campaign_id: campaign.id, campaign_channel_id: channel.id,
          event_name: "support", value_cents: 2_500, currency: "USD", source: "support", external_id: "support-#{support.id}"
        )
      end

      it "puts the money into the campaign report" do
        support = attributed(amount_cents: 2_500)
        support.mark_paid!(stripe_session_for(support))

        report = CampaignReport.call(campaign)
        expect(report[:totals]).to include(conversions: 1, conversion_value_cents: 2_500)
        expect(report[:channels].find { |c| c[:key] == "reddit_ads" }).to include(conversions: 1, conversion_value_cents: 2_500)
      end

      it "records one conversion however many times it is settled" do
        support = attributed
        3.times { support.mark_paid!(stripe_session_for(support)) }

        expect(Conversion.where(source: "support").count).to eq(1)
      end

      it "stays paid even if the conversion cannot be written" do
        support = attributed
        allow(Conversion).to receive(:record_for_click!).and_raise(ActiveRecord::StatementInvalid, "boom")

        expect(support.mark_paid!(stripe_session_for(support))).to be(true)
        expect(support.reload.status).to eq("paid")
      end

      it "records no conversion for a supporter who arrived without a click" do
        expect { support.mark_paid!(stripe_session_for(support)) }.not_to change(Conversion, :count)
      end
    end

    describe "#source" do
      let(:campaign) { launch_campaign(user) }
      let(:channel) { campaign.channels.find_by!(key: "reddit_ads") }
      let(:link) { channel.links.first }

      it "names the campaign channel first" do
        support = create_pending_support(page, campaign_channel: channel, link_campaign: campaign, link: link,
                                               utm: { "source" => "newsletter" }, referrer: "https://news.ycombinator.com/item?id=1")

        expect(support.source).to eq(kind: "channel", label: "Reddit Ads · #{campaign.name}")
      end

      it "then the link, by title or by code" do
        titled = create(:link, user: user, title: "Bio link")
        bare = create(:link, user: user)

        expect(create_pending_support(page, link: titled, utm: { "source" => "x" }).source).to eq(kind: "link", label: "Bio link")
        expect(create_pending_support(page, link: bare).source).to eq(kind: "link", label: bare.lookup_code)
      end

      it "then the UTM source, then the referring site, then Direct" do
        expect(create_pending_support(page, utm: { "source" => "newsletter" }, referrer: "https://t.co/x").source)
          .to eq(kind: "utm", label: "newsletter")
        expect(create_pending_support(page, referrer: "https://www.youtube.com/watch?v=abc").source)
          .to eq(kind: "referrer", label: "youtube.com")
        expect(create_pending_support(page, referrer: "not a url").source).to eq(kind: "direct", label: "Direct")
        expect(create_pending_support(page).source).to eq(kind: "direct", label: "Direct")
      end
    end

    describe "#apply_refund!" do
      let(:campaign) { launch_campaign(user) }
      let(:link) { campaign.channels.first.links.first }
      let(:click) { Click.create!(link: link, is_bot: false, uid: "RefundClick00001") }
      let(:support) do
        create_pending_support(page, amount_cents: 2_000, click: click, link: link, link_campaign: campaign,
                                     campaign_channel: link.campaign_channel)
      end

      before { support.mark_paid!(stripe_session_for(support)) }

      def charge(**attributes)
        Stripe::Charge.construct_from({ id: "ch_1", amount: 2_000, amount_refunded: 0, refunded: false, currency: "usd",
                                        payment_intent: support.stripe_payment_intent_id }.merge(attributes))
      end

      it "withdraws a fully refunded support and its conversion" do
        support.apply_refund!(charge(amount_refunded: 2_000, refunded: true))

        expect(support.reload.status).to eq("refunded")
        expect(Conversion.where(source: "support")).to be_empty
        expect(CampaignReport.call(campaign)[:totals]).to include(conversions: 0, conversion_value_cents: 0)
      end

      it "keeps a partly refunded support at what the creator kept" do
        support.apply_refund!(charge(amount_refunded: 500))

        expect(support.reload).to have_attributes(status: "paid", amount_cents: 1_500)
        expect(Conversion.find_by(source: "support").value_cents).to eq(1_500)
      end

      it "gives the same answer when Stripe repeats the event" do
        2.times { support.apply_refund!(charge(amount_refunded: 500)) }

        expect(support.reload.amount_cents).to eq(1_500)
      end

      it "ignores a refund for something that was never paid" do
        pending_support = create_pending_support(page)

        expect(pending_support.apply_refund!(charge(amount_refunded: 2_000, refunded: true))).to be(false)
        expect(pending_support.reload.status).to eq("pending")
      end

      it "never touches a conversion a customer recorded themselves with a look-alike id" do
        stranger = create(:user)
        their_click = Click.create!(link: create(:link, user: stranger), is_bot: false, uid: "StrangerClick001")
        Conversion.record_for_click!(their_click, event_name: "support", external_id: "support-#{support.id}", source: "api")

        support.apply_refund!(charge(amount_refunded: 2_000, refunded: true))

        expect(Conversion.where(source: "api").count).to eq(1)
      end
    end
  end

  describe CreatorAccount do
    it "is ready only when Stripe says it can charge and onboarding is complete" do
      account = CreatorAccount.create!(user: user, stripe_account_id: "acct_x")
      expect(account).not_to be_ready

      account.sync_from!(Stripe::Account.construct_from(id: "acct_x", charges_enabled: true, payouts_enabled: false,
                                                        details_submitted: false, country: "DE", default_currency: "eur"))
      expect(account).to have_attributes(ready?: false, country: "DE", default_currency: "EUR")

      account.sync_from!(Stripe::Account.construct_from(id: "acct_x", charges_enabled: true, payouts_enabled: true,
                                                        details_submitted: true, country: "DE", default_currency: "eur"))
      expect(account).to be_ready
    end
  end

  describe "plan fees" do
    it "falls as the plan grows, and names the next step down" do
      expect(PlanEntitlements.support_fee(user)).to eq(tier: "free", bps: 500, percent: 5.0, next: { tier: "creator", bps: 300, percent: 3.0 })

      user.plan.update!(name: "Creator")
      expect(PlanEntitlements.support_fee(User.find(user.id))).to include(bps: 300, next: { tier: "influencer", bps: 200, percent: 2.0 })

      user.plan.update!(name: "Influencer")
      expect(PlanEntitlements.support_fee(User.find(user.id))).to include(bps: 200, next: { tier: "business", bps: 0, percent: 0.0 })

      user.plan.update!(name: "Business")
      expect(PlanEntitlements.support_fee(User.find(user.id))).to eq(tier: "business", bps: 0, percent: 0.0, next: nil)
    end

    it "rounds the fee to the cent" do
      expect(SupportPayments.fee_cents(1_500, 500)).to eq(75)
      expect(SupportPayments.fee_cents(333, 300)).to eq(10)
      expect(SupportPayments.fee_cents(1_500, 0)).to eq(0)
    end
  end

  describe "deleting an account" do
    before { StripeMock.start }
    after { StripeMock.stop }

    it "takes the Stripe connection, the page and every support with it" do
      campaign = launch_campaign(user)
      link = campaign.channels.first.links.first
      click = Click.create!(link: link, is_bot: false, uid: "DeleteClick00001")
      support = create_pending_support(page, click: click, link: link, link_campaign: campaign, campaign_channel: link.campaign_channel)
      support.mark_paid!(stripe_session_for(support))
      create_pending_support(page)

      expect { user.destroy! }.not_to raise_error
      [ CreatorAccount, SupportPage, Support, Conversion ].each do |model|
        expect(model.count).to eq(0), "#{model} rows left behind"
      end
    end

    it "keeps a support, unattributed, when only the link it came through is deleted" do
      link = create(:link, user: user, title: "Bio link")
      click = Click.create!(link: link, is_bot: false, uid: "KeepClick0000001")
      support = create_pending_support(page, click: click, link: link, link_campaign_id: link.link_campaign_id)
      support.mark_paid!(stripe_session_for(support))

      link.destroy!

      expect(support.reload).to have_attributes(status: "paid", click_id: nil, link_id: nil)
      expect(support.source).to eq(kind: "direct", label: "Direct")
    end
  end
end
