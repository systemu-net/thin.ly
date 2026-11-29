require "rails_helper"

RSpec.describe PageMetrics do
  def member_payment(membership, amount_cents: 700, fee_cents: 35, refunded_cents: 0, paid_at: 2.days.ago, currency: "USD")
    MembershipPayment.create!(
      membership: membership, stripe_invoice_id: "in_#{SecureRandom.hex(6)}", amount_cents: amount_cents,
      fee_cents: fee_cents, refunded_cents: refunded_cents, currency: currency, paid_at: paid_at
    )
  end

  describe ".earning" do
    let!(:tips_creator) { paying_customer(plan: "creator") }
    let!(:tips_page) { make_creator_ready(tips_creator) }
    let!(:members_page) { make_members_creator(create(:user), handle: "lena") }
    let!(:tip) { create_paid_support(tips_page, amount_cents: 1_500, paid_at: 3.days.ago) }

    before do
      create_paid_support(tips_page, amount_cents: 2_000).update!(status: "refunded")

      membership = create_membership(members_page)
      member_payment(membership)
      member_payment(membership, refunded_cents: 700, paid_at: 1.day.ago) # given back in full
      # Recorded from a payment intent before the invoice arrived: no money yet.
      MembershipPayment.create!(stripe_invoice_id: "in_pending", stripe_payment_intent_id: "pi_pending")

      last_month = make_creator_ready(create(:user))
      create_paid_support(last_month, amount_cents: 900, paid_at: 45.days.ago)

      create_pending_support(make_creator_ready(create(:user)))
      make_creator_ready(create(:user), enabled: false) # Stripe ready, support off
      create(:user)                                     # made a page, never set up payments
      create(:user, onboarding: "fan")                  # a fan's private page
    end

    subject(:earning) { described_class.earning }

    it "counts the pages that took a support or a membership payment in the last 30 days" do
      expect(earning).to include(days: 30, pages: 2, pages_prior: 1, supports: 1, member_payments: 1)
    end

    it "adds up what those pages took and thin.ly's cut, leaving out refunds" do
      expect(earning[:paid_cents]).to eq(1_500 + 700)
      expect(earning[:fee_cents]).to eq(tip.platform_fee_cents + 35)
      expect(tip.platform_fee_cents).to be_positive
      expect(earning[:currencies]).to eq(%w[USD])
    end

    it "shows the actual figures next to the planning assumptions" do
      expect(earning).to include(members_now: 1, on_paid_plan: 1, assumed: PageMetrics::ASSUMED)
    end

    it "measures progress against 1% of the category unless a goal is set" do
      expect(earning).to include(goal: 20_000, progress: 0.0001)
      expect(earning[:goal_basis]).to include("1%")

      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("EARNING_PAGES_GOAL").and_return("5,000")
      expect(described_class.earning).to include(goal: 5_000, goal_basis: nil, progress: 0.0004)
    end

    it "follows creators from making a page to being paid, leaving out fans" do
      # Pages: the two earning, last month's, the pending one, support off, never set up.
      expect(earning[:funnel]).to eq(pages: 6, taking_payments: 4, ever_paid: 3, earning: 2)
    end

    it "says when support payments are switched off on the server" do
      allow(SupportPayments).to receive(:enabled?).and_return(false)
      expect(described_class.earning[:switched_on]).to be(false)
    end

    it "names the currencies it added together" do
      member_payment(Membership.last, amount_cents: 500, currency: "EUR")
      expect(described_class.earning[:currencies]).to eq(%w[EUR USD])
    end
  end

  describe ".landing" do
    let(:business) { paying_customer(plan: "business") }
    let(:creator) { paying_customer(plan: "creator") }
    let(:untouched) { paying_customer(plan: "creator") }
    let(:free) { create(:user) }

    before do
      # A paying customer whose old page still gets visitors, and whose personal page earns.
      viewed = create(:brand_page, :with_published_version, user: business)
      [ viewed, viewed.reload.published_version ].each { |page| page.update_columns(created_at: 60.days.ago, updated_at: 60.days.ago) }
      create(:page_view, brand_page: viewed.published_version, visited_at: 2.days.ago)
      create(:page_view, brand_page: viewed.published_version, visited_at: 40.days.ago)
      create_paid_support(make_creator_ready(business), paid_at: 1.day.ago)

      create(:brand_page, user: creator) # edited today
      create(:brand_page, user: untouched).update_columns(created_at: 90.days.ago, updated_at: 90.days.ago)
      create(:brand_page, user: free)
    end

    subject(:landing) { described_class.landing }

    it "counts landing pages, how many are live and how they were used in the last 30 days" do
      expect(landing).to include(days: 30, accounts: 4, pages: 4, live: 1, made: 2, views: 1, in_use: 3)
    end

    it "shows how many paying customers have one and how many still use it" do
      biz = PlanCatalog.monthly_cents("business", "month")
      cre = PlanCatalog.monthly_cents("creator", "month")
      expect(landing[:paying]).to eq(customers: 3, mrr_cents: biz + cre + cre)
      expect(landing[:paying_in_use]).to eq(customers: 2, mrr_cents: biz + cre)
    end

    it "lists the paying customers who use them, most revenue first" do
      rows = landing[:customers]
      expect(rows.map { |row| row[:user_id] }).to eq([ business.id, creator.id ])
      expect(rows.first).to include(
        email: business.email, plan: "business", interval: "month", pages: 1, live: 1, views: 1, earning_page: true
      )
      expect(rows.last).to include(plan: "creator", pages: 1, live: 0, views: 0, earning_page: false)
      expect(rows.last[:last_edited_at]).to be_present
    end

    it "is empty when nobody uses landing pages" do
      BrandPage.update_all(updated_at: 90.days.ago)
      PageView.delete_all
      expect(described_class.landing).to include(in_use: 0, customers: [], paying_in_use: { customers: 0, mrr_cents: 0 })
    end
  end
end
