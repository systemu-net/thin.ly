require "rails_helper"

# rubocop:disable Metrics/BlockLength
RSpec.describe StripeAccounts do
  # spec/support/stripe_accounts.rb clears every Stripe setting and the
  # credentials; these set what each example needs.
  def credentials(key: "sk_shared", secret: "whsec_shared")
    allow(described_class).to receive(:credential).with(:stripe_secret_key).and_return(key)
    allow(described_class).to receive(:credential).with(:stripe_webhook_signing_secret).and_return(secret)
  end

  describe "before the split" do
    before { credentials }

    it "is off unless STRIPE_SPLIT says otherwise" do
      expect(described_class.split?).to be(false)
    end

    it "gives both products today's key and secret" do
      expect(described_class.thinly_key).to eq("sk_shared")
      expect(described_class.levelcode_key).to eq("sk_shared")
      expect(described_class.thinly_webhook_secret).to eq("whsec_shared")
      expect(described_class.levelcode_webhook_secret).to eq("whsec_shared")
    end

    it "still follows an environment key over the credentials, for both" do
      ENV["STRIPE_SECRET_KEY"] = "sk_env"
      expect(described_class.thinly_key).to eq("sk_env")
      expect(described_class.levelcode_key).to eq("sk_env")
    end

    it "boots" do
      expect { described_class.verify! }.not_to raise_error
    end
  end

  describe "after the split" do
    before do
      credentials
      ENV["STRIPE_SPLIT"] = "true"
      ENV["STRIPE_SECRET_KEY"] = "sk_thinly"
      ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_thinly"
    end

    it "sends thin.ly to its own account and keeps LevelCode on today's" do
      expect(described_class.thinly_key).to eq("sk_thinly")
      expect(described_class.levelcode_key).to eq("sk_shared")
      expect(described_class.levelcode_opts).to eq(api_key: "sk_shared")
      expect(described_class.thinly_webhook_secret).to eq("whsec_thinly")
      expect(described_class.levelcode_webhook_secret).to eq("whsec_shared")
    end

    it "prefers LevelCode's own settings when they are set" do
      ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_levelcode"
      ENV["LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_levelcode"
      expect(described_class.levelcode_key).to eq("sk_levelcode")
      expect(described_class.levelcode_webhook_secret).to eq("whsec_levelcode")
    end

    it "never falls back to the credentials for thin.ly, which are LevelCode's account" do
      ENV.delete("STRIPE_SECRET_KEY")
      expect(described_class.thinly_key).to be_nil
      expect { described_class.verify! }.to raise_error(StripeAccounts::ConfigurationError, /STRIPE_SECRET_KEY/)
    end

    it "refuses to boot when both products would use one key" do
      ENV["STRIPE_SECRET_KEY"] = "sk_shared"
      expect { described_class.verify! }.to raise_error(StripeAccounts::ConfigurationError, /same Stripe key/)
    end

    it "refuses to boot when both products would use one webhook secret" do
      ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_shared"
      expect { described_class.verify! }.to raise_error(StripeAccounts::ConfigurationError, /same webhook secret/)
    end

    it "boots when the two accounts are set apart" do
      expect { described_class.verify! }.not_to raise_error
    end

    it "will not start a production split with a sandbox key" do
      allow(Rails.env).to receive(:production?).and_return(true)
      credentials(key: "sk_live_original")
      ENV["STRIPE_SECRET_KEY"] = "sk_test_destination"
      expect { described_class.verify! }.to raise_error(StripeAccounts::ConfigurationError, /live Stripe keys/)
    end
  end

  it "does not interpret a mistyped operator setting as a switch to another account or a freeze" do
    ENV["STRIPE_SPLIT"] = "disabled"
    ENV["THINLY_BILLING_FROZEN"] = "no"
    expect { described_class.split? }.to raise_error(StripeAccounts::ConfigurationError, /STRIPE_SPLIT/)
    expect { described_class.billing_frozen? }.to raise_error(StripeAccounts::ConfigurationError, /THINLY_BILLING_FROZEN/)
  end

  it "has no per-request key when there is no key at all, so calls fall back to the global one" do
    expect(described_class.levelcode_opts).to eq({})
  end

  describe ".billing_frozen?" do
    it "follows THINLY_BILLING_FROZEN" do
      expect(described_class.billing_frozen?).to be(false)
      ENV["THINLY_BILLING_FROZEN"] = "true"
      expect(described_class.billing_frozen?).to be(true)
    end
  end

  describe ".ensure_thinly_customer!" do
    let(:user) { create(:user) }

    before { user.update_columns(stripe_id: "cus_old") }

    context "before the split" do
      it "trusts the stored customer without asking Stripe" do
        expect(Stripe::Customer).not_to receive(:retrieve)
        expect(described_class.ensure_thinly_customer!(user)).to eq("cus_old")
      end

      it "makes one for someone who has none (a LevelCode signup)" do
        user.update_columns(stripe_id: nil)
        allow(Stripe::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_new"))

        expect(described_class.ensure_thinly_customer!(user)).to eq("cus_new")
        expect(user.reload.stripe_id).to eq("cus_new")
      end

      it "makes none for a fan" do
        user.update_columns(onboarding: "fan", stripe_id: nil)
        expect(Stripe::Customer).not_to receive(:create)
        expect(described_class.ensure_thinly_customer!(user)).to be_nil
      end
    end

    context "after the split" do
      before do
        ENV["STRIPE_SPLIT"] = "true"
        allow(Stripe::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_thinly"))
      end

      it "keeps a customer that exists in thin.ly's account" do
        allow(Stripe::Customer).to receive(:retrieve).with("cus_old").and_return(Stripe::Customer.construct_from(id: "cus_old"))
        expect(described_class.ensure_thinly_customer!(user)).to eq("cus_old")
        expect(Stripe::Customer).not_to have_received(:create)
      end

      it "replaces one missing from thin.ly's account, keeping it as the LevelCode customer" do
        allow(Stripe::Customer).to receive(:retrieve)
          .and_raise(Stripe::InvalidRequestError.new("No such customer: 'cus_old'", "id", http_status: 404))

        expect(described_class.ensure_thinly_customer!(user)).to eq("cus_thinly")
        user.reload
        expect(user.stripe_id).to eq("cus_thinly")
        expect(user.levelcode_stripe_id).to eq("cus_old")
        expect(user.thinly_subscription.customer_id).to eq("cus_thinly")
      end

      it "treats a deleted customer as missing" do
        allow(Stripe::Customer).to receive(:retrieve).and_return(Stripe::Customer.construct_from(id: "cus_old", deleted: true))
        expect(described_class.ensure_thinly_customer!(user)).to eq("cus_thinly")
      end

      it "doesn't overwrite a LevelCode customer it already knows" do
        user.update_columns(levelcode_stripe_id: "cus_levelcode")
        allow(Stripe::Customer).to receive(:retrieve)
          .and_raise(Stripe::InvalidRequestError.new("No such customer", "id", http_status: 404))

        described_class.ensure_thinly_customer!(user)
        expect(user.reload.levelcode_stripe_id).to eq("cus_levelcode")
      end

      it "lets other Stripe errors through rather than making a duplicate" do
        allow(Stripe::Customer).to receive(:retrieve).and_raise(Stripe::APIConnectionError.new("network"))
        expect { described_class.ensure_thinly_customer!(user) }.to raise_error(Stripe::APIConnectionError)
        expect(Stripe::Customer).not_to have_received(:create)
      end
    end
  end
end
# rubocop:enable Metrics/BlockLength
