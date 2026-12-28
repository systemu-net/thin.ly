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
      ENV["THINLY_BILLING_FROZEN"] = "true"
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
        .with("cus_ref", hash_including(amount: 1000), source.merge(idempotency_key: "thinly-balance-source-cus_ref--1000"))
    end

    it "never sends a LevelCode-only balance to the same person's separate thin.ly customer" do
      referrer.update_columns(stripe_id: "cus_unrelated")
      outcomes = described_class.new(card_map: card_map, apply: true, out: out).call
      expect(outcomes.first.status).to eq(:skipped)
      expect(Stripe::Customer).not_to have_received(:create_balance_transaction)
    end

    it "does not assume ownership of a customer linked to two users" do
      create(:user).update_columns(levelcode_stripe_id: "cus_ref")
      outcomes = described_class.new(card_map: card_map, apply: true, out: out).call
      expect(outcomes.first.note).to include("ambiguous")
      expect(Stripe::Customer).not_to have_received(:create_balance_transaction)
    end

    it "leaves a balance alone when the person also pays for LevelCode" do
      CreditWallet.create!(user: referrer, product: "levelcode", plan_key: "orbits_pro", input_cap: 1, output_cap: 1,
                           period_start: 1.day.ago, period_end: 1.month.from_now, overage_policy: "throttle")

      outcomes = described_class.new(card_map: card_map, apply: true, out: out).call

      expect(outcomes.first.status).to eq(:skipped)
      expect(Stripe::Customer).not_to have_received(:create_balance_transaction)
    end

    it "only reports in a dry run" do
      ENV.delete("THINLY_BILLING_FROZEN")
      described_class.new(card_map: card_map, apply: false, out: out).call
      expect(Stripe::Customer).not_to have_received(:create_balance_transaction)
    end

    it "will not move credit once billing is open again" do
      ENV.delete("THINLY_BILLING_FROZEN")
      expect { described_class.new(card_map: card_map, apply: true, out: out).call }
        .to raise_error(StripeSplit::Error, /THINLY_BILLING_FROZEN/)
      expect(Stripe::Customer).not_to have_received(:create_balance_transaction)
    end
  end

  describe "StripeSplit::Setup.keep_levelcode_customers" do
    it "keeps each current customer as the LevelCode customer" do
      ENV["THINLY_BILLING_FROZEN"] = "true"
      user = create(:user)
      user.update_columns(stripe_id: "cus_shared")
      fan = create(:user)
      fan.update_columns(stripe_id: nil)

      StripeSplit::Setup.keep_levelcode_customers(apply: true, out: out)

      expect(user.reload.levelcode_stripe_id).to eq("cus_shared")
      expect(fan.reload.levelcode_stripe_id).to be_nil
    end

    it "refuses to snapshot customers while new checkouts can still open" do
      expect { StripeSplit::Setup.keep_levelcode_customers(apply: true, out: out) }
        .to raise_error(StripeSplit::Error, /THINLY_BILLING_FROZEN/)
    end

    it "won't run after the split, when stripe_id is no longer LevelCode's" do
      split!
      expect { StripeSplit::Setup.keep_levelcode_customers(apply: true, out: out) }
        .to raise_error(StripeSplit::Error, /before turning STRIPE_SPLIT on/)
    end
  end

  describe "StripeSplit::Setup.check" do
    before do
      ENV["STRIPE_SECRET_KEY"] = source[:api_key]
      ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = target[:api_key]
    end

    it "reports distinct staged accounts, never their keys" do
      expect(StripeSplit::Setup.check(out: out)).to be(true)
      expect(out.string).to include("acct_levelcode", "Next thin.ly: acct_thinly", "test mode")
      expect(out.string).not_to include("sk_test_")
    end

    it "does not report readiness before a destination has been staged" do
      ENV.delete("THINLY_NEXT_STRIPE_SECRET_KEY")
      expect(StripeSplit::Setup.check(out: out)).to be(false)
      expect(out.string).to include("THINLY_NEXT_STRIPE_SECRET_KEY")
    end

    it "rejects a second key belonging to the same account before the split" do
      ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = "sk_test_another_levelcode_key"
      expect(StripeSplit::Setup.check(out: out)).to be(false)
      expect(out.string).to include("nothing to move")
    end

    it "rejects a different current thin.ly account from the one being copied" do
      ENV["LEVELCODE_STRIPE_SECRET_KEY"] = source[:api_key]
      ENV["STRIPE_SECRET_KEY"] = target[:api_key]
      expect(StripeSplit::Setup.check(out: out)).to be(false)
      expect(out.string).to include("same source account")
    end

    it "stops on unknown or mixed key modes before calling Stripe" do
      %w[pk_test_public wrong sk_live_destination rk_live_destination].each do |key|
        ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = key
        expect(StripeSplit::Setup.check(out: out)).to be(false)
        expect(out.string).not_to include(key)
      end
      expect(Stripe::Account).not_to have_received(:retrieve)
    end

    it "rejects two sandbox keys in production" do
      allow(Rails.env).to receive(:production?).and_return(true)
      expect(StripeSplit::Setup.check(out: out)).to be(false)
      expect(Stripe::Account).not_to have_received(:retrieve)
    end

    it "requires production charges and payouts even for separate accounts" do
      allow(Rails.env).to receive(:production?).and_return(true)
      ENV["STRIPE_SECRET_KEY"] = "sk_live_source"
      ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = "rk_live_target"
      allow(Stripe::Account).to receive(:retrieve).with(nil, { api_key: "rk_live_target" })
        .and_return(Stripe::Account.construct_from(id: "acct_new", charges_enabled: true, payouts_enabled: false))
      expect(StripeSplit::Setup.check(out: out)).to be(false)
      expect(out.string).to include("payouts")
    end

    it "does not print a Stripe authentication exception containing key material" do
      allow(Stripe::Account).to receive(:retrieve).and_raise(Stripe::AuthenticationError.new("bad sk_test_example"))
      expect(StripeSplit::Setup.check(out: out)).to be(false)
      expect(out.string).to include("Stripe::AuthenticationError")
      expect(out.string).not_to include("sk_test_")
    end

    it "objects when the split is on but both keys reach one account" do
      split!
      allow(Stripe::Account).to receive(:retrieve).and_return(Stripe::Account.construct_from(id: "acct_same"))
      expect(StripeSplit::Setup.check(out: out)).to be(false)
    end
  end

  it "requires exactly APPLY=1 to write" do
    expect(StripeSplit.apply?("1")).to be(true)
    [ nil, "", "0" ].each { |value| expect(StripeSplit.apply?(value)).to be(false) }
    %w[true dry-run no].each do |value|
      expect { StripeSplit.apply?(value) }.to raise_error(StripeSplit::Error, /APPLY=1/)
    end
  end
end
# rubocop:enable Metrics/BlockLength
