require "rails_helper"

# rubocop:disable Metrics/BlockLength
RSpec.describe "StripeSplit balances and setup" do
  let(:source) { { api_key: "sk_test_levelcode" } }
  let(:target) { { api_key: "sk_test_thinly" } }
  let(:out) { StringIO.new }

  def list(*objects)
    Stripe::ListObject.construct_from(object: "list", data: objects, has_more: false, url: "/v1/x")
  end

  def split!
    ENV["STRIPE_SPLIT"] = "true"
    ENV["STRIPE_SECRET_KEY"] = "sk_test_thinly"
    ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_thinly"
    ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
  end

  before do
    allow(Stripe::Account).to receive(:retrieve) do |_id, opts|
      Stripe::Account.construct_from(id: opts == target ? "acct_thinly" : "acct_levelcode")
    end
  end

  describe StripeSplit::Balances do
    let(:card_map) { StripeSplit::CardMap.new([]) }
    let!(:referrer) { create(:user).tap { |user| user.update_columns(stripe_id: "cus_ref", levelcode_stripe_id: "cus_ref") } }

    before do
      split!
      allow(Stripe::Customer).to receive(:list).and_return(
        list(Stripe::Customer.construct_from(id: "cus_ref", balance: -1000, currency: "usd"),
             Stripe::Customer.construct_from(id: "cus_zero", balance: 0))
      )
      allow(Stripe::Customer).to receive(:create_balance_transaction)
    end

    it "moves a referral credit as a matching pair of entries" do
      described_class.new(card_map: card_map, apply: true, out: out).call

      expect(Stripe::Customer).to have_received(:create_balance_transaction)
        .with("cus_ref", hash_including(amount: -1000), target.merge(idempotency_key: "thinly-balance-cus_ref--1000"))
      expect(Stripe::Customer).to have_received(:create_balance_transaction)
        .with("cus_ref", hash_including(amount: 1000), source)
    end

    it "leaves a balance alone when the person also pays for LevelCode" do
      CreditWallet.create!(user: referrer, product: "levelcode", plan_key: "orbits_pro", input_cap: 1, output_cap: 1,
                           period_start: 1.day.ago, period_end: 1.month.from_now, overage_policy: "throttle")

      outcomes = described_class.new(card_map: card_map, apply: true, out: out).call

      expect(outcomes.first.status).to eq(:skipped)
      expect(Stripe::Customer).not_to have_received(:create_balance_transaction)
    end

    it "only reports in a dry run" do
      described_class.new(card_map: card_map, apply: false, out: out).call
      expect(Stripe::Customer).not_to have_received(:create_balance_transaction)
    end
  end

  describe "StripeSplit::Setup.keep_levelcode_customers" do
    it "keeps each current customer as the LevelCode customer" do
      user = create(:user)
      user.update_columns(stripe_id: "cus_shared")
      fan = create(:user)
      fan.update_columns(stripe_id: nil)

      StripeSplit::Setup.keep_levelcode_customers(apply: true, out: out)

      expect(user.reload.levelcode_stripe_id).to eq("cus_shared")
      expect(fan.reload.levelcode_stripe_id).to be_nil
    end

    it "won't run after the split, when stripe_id is no longer LevelCode's" do
      split!
      expect { StripeSplit::Setup.keep_levelcode_customers(apply: true, out: out) }
        .to raise_error(StripeSplit::Error, /before turning STRIPE_SPLIT on/)
    end
  end

  describe "StripeSplit::Setup.check" do
    it "is satisfied before the split and names each key's account, never the key" do
      allow(StripeAccounts).to receive(:credential).with(:stripe_secret_key).and_return("sk_test_shared_secret_value")
      allow(Stripe::Account).to receive(:retrieve).and_return(Stripe::Account.construct_from(id: "acct_shared"))

      expect(StripeSplit::Setup.check(out: out)).to be(true)
      expect(out.string).to include("acct_shared")
      expect(out.string).not_to include("sk_test_shared_secret_value")
    end

    it "objects when the split is on but both keys reach one account" do
      split!
      allow(Stripe::Account).to receive(:retrieve).and_return(Stripe::Account.construct_from(id: "acct_same"))
      expect(StripeSplit::Setup.check(out: out)).to be(false)
    end
  end
end
# rubocop:enable Metrics/BlockLength
