require "rails_helper"

# rubocop:disable Metrics/BlockLength
RSpec.describe User, "with separate Stripe accounts for thin.ly and LevelCode" do
  before do
    allow(Stripe::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_new"))
  end

  # Not the factory, which skips Stripe customers.
  def sign_up(**attributes)
    described_class.create!(
      email: "person#{SecureRandom.hex(4)}@example.com", password: "password123", terms_accepted: true, **attributes
    )
  end

  it "records thin.ly as the product someone signed up through, unless told otherwise" do
    expect(sign_up.signup_product).to eq("thinly")
  end

  it "knows only the two products" do
    user = described_class.new(signup_product: "other")
    user.validate
    expect(user.errors[:signup_product]).to be_present
  end

  it "gives a thin.ly signup a customer that, before the split, is also LevelCode's" do
    user = sign_up
    expect(user.stripe_id).to eq("cus_new")
    expect(user.levelcode_stripe_id).to eq("cus_new")
  end

  it "gives a thin.ly signup after the split a customer of thin.ly's only" do
    ENV["STRIPE_SPLIT"] = "true"
    user = sign_up
    expect(user.stripe_id).to eq("cus_new")
    expect(user.levelcode_stripe_id).to be_nil
  end

  it "gives a LevelCode signup no thin.ly customer" do
    user = sign_up(signup_product: "levelcode")
    expect(Stripe::Customer).not_to have_received(:create)
    expect(user.stripe_id).to be_nil
  end

  it "records LevelCode for a Google signup that came through LevelCode" do
    payload = { "email_verified" => true, "sub" => "google-#{SecureRandom.hex(3)}", "email" => "g#{SecureRandom.hex(3)}@example.com" }
    expect(described_class.from_google(payload, terms_accepted: true, product: "levelcode").signup_product).to eq("levelcode")
  end

  describe "deletion" do
    let(:thinly_customer) { instance_double(Stripe::Customer, delete: true) }
    let(:levelcode_customer) { instance_double(Stripe::Customer, delete: true) }

    it "deletes the one shared customer once before the split" do
      user = sign_up
      allow(Stripe::Customer).to receive(:retrieve).with("cus_new").and_return(thinly_customer)

      user.destroy!

      expect(thinly_customer).to have_received(:delete).once
    end

    it "deletes both customers after the split, each in its own account" do
      user = sign_up
      user.update_columns(stripe_id: "cus_thinly", levelcode_stripe_id: "cus_levelcode")
      ENV["STRIPE_SPLIT"] = "true"
      ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
      allow(Stripe::Customer).to receive(:retrieve).with("cus_thinly").and_return(thinly_customer)
      allow(Stripe::Customer).to receive(:retrieve)
        .with("cus_levelcode", { api_key: "sk_test_levelcode" }).and_return(levelcode_customer)

      user.destroy!

      expect(thinly_customer).to have_received(:delete)
      expect(levelcode_customer).to have_received(:delete)
    end
  end
end
# rubocop:enable Metrics/BlockLength
