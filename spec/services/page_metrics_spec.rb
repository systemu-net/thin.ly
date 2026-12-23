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
end
