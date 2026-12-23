require "rails_helper"

RSpec.describe Referrals do
  let!(:lena) do
    create(:user, stripe_id: "cus_lena").tap { |u| u.profile.update!(handle: "lena", display_name: "Lena") }
  end

  def referred_customer(ref: "lena", stripe_id: "cus_friend_#{SecureRandom.hex(3)}")
    create(:user, stripe_id: stripe_id, signup_attribution: { "source" => "ref", "params" => { "ref" => ref } })
      .tap { |u| u.profile.update!(display_name: "Kai") }
  end

  def first_payment(user)
    subscription = user.thinly_subscription
    subscription.update_columns(status: "active", interval: "month", subscription_id: "sub_#{SecureRandom.hex(4)}")
    RevenueLedger.apply!(subscription, mrr_cents: 900, status: "active")
  end

  before do
    allow(Stripe::Customer).to receive(:create_balance_transaction)
    ActionMailer::Base.deliveries.clear
  end

  describe ".preserve_for_rename!" do
    it "keeps signups with the original profile across assignment, release and reuse" do
      original = referred_customer
      unmatched = referred_customer(ref: "lena-studio")
      lena.profile.update!(handle: "lena-studio")
      expect(described_class.referrer_of(unmatched.reload)).to be_nil
      expect(described_class.summary(lena)).to include(friends_signed_up: 1)

      during = referred_customer(ref: "Lena-Studio")
      lena.profile.update!(handle: "member-lena")
      successor = create(:user)
      successor.profile.update!(handle: "lena-studio")
      replacement = create(:user)
      replacement.profile.update!(handle: "lena")
      fresh = referred_customer(ref: "lena-studio")

      expect(described_class.referrer_of(original.reload)).to eq(lena)
      expect(described_class.referrer_of(during.reload)).to eq(lena)
      expect(described_class.referrer_of(unmatched.reload)).to be_nil
      expect(described_class.referrer_of(fresh)).to eq(successor)
      expect(SignupAttribution.ref_of(during)).to eq("Lena-Studio")
      first_payment(original)
      expect(described_class.summary(lena)).to include(friends_signed_up: 2, friends_paying: 1)
      expect(described_class.summary(successor)).to include(friends_signed_up: 1, friends_paying: 0)
      expect(described_class.summary(replacement)).to include(friends_signed_up: 0)
    end

    it "does not let signup input select the referring profile" do
      friend = create(:user)
      forged = { "referral_profile_id" => create(:user).profile.id }
      SignupAttribution.stamp!(friend, forged.merge("params" => forged.merge("ref" => lena.profile.handle)))
      expect(described_class.referrer_of(friend.reload)).to eq(lena)
      expect(friend.signup_attribution["referral_profile_id"]).to eq(lena.profile.id)
      lena.profile.update!(handle: "lena-studio")
      expect(described_class.referrer_of(friend.reload)).to eq(lena)
    end

    it "rolls back legacy attribution if the rename does not commit" do
      friend = referred_customer
      Profile.transaction(requires_new: true) do
        lena.profile.update!(handle: "lena-studio")
        expect(friend.reload.signup_attribution["referral_profile_id"]).to eq(lena.profile.id)
        raise ActiveRecord::Rollback
      end
      expect(lena.profile.reload.handle).to eq("lena")
      expect(friend.reload.signup_attribution).not_to have_key("referral_profile_id")
    end
  end

  it "credits both people $10 when the friend makes a first payment, and only then" do
    friend = referred_customer
    ActionMailer::Base.deliveries.clear

    described_class.on_first_payment!(first_payment(friend))

    expect(Stripe::Customer).to have_received(:create_balance_transaction)
      .with("cus_lena", hash_including(amount: -1_000, currency: "usd"))
    expect(Stripe::Customer).to have_received(:create_balance_transaction)
      .with(friend.stripe_id, hash_including(amount: -1_000, description: a_string_including("@lena")))
    expect(ActionMailer::Base.deliveries.map(&:subject)).to contain_exactly(
      "Kai joined thin.ly — you've earned $10", "$10 off your next thin.ly bill, thanks to Lena"
    )
    expect(described_class.summary(lena)).to include(friends_signed_up: 1, friends_paying: 1, earned_cents: 1_000, rewards_left_this_year: 11)
  end

  it "pays once per friend, even if their payments start again later" do
    friend = referred_customer
    described_class.on_first_payment!(first_payment(friend))
    described_class.on_first_payment!(AccountEvent.new(name: AccountEvent::MRR_NEW, user: friend))
    expect(AccountEvent.named("referral.rewarded").count).to eq(1)
  end

  it "ignores an expansion, a self-referral, an unknown handle and the sales team's links" do
    expect(described_class.on_first_payment!(AccountEvent.new(name: AccountEvent::MRR_EXPANSION, user: lena))).to be_nil

    lena.update!(signup_attribution: { "params" => { "ref" => "lena" } })
    expect(described_class.referrer_of(lena)).to be_nil
    expect(described_class.referrer_of(referred_customer(ref: "nobody_here"))).to be_nil

    rep = create(:user, role: "sales").tap { |u| u.profile.update!(handle: "maria") }
    expect(described_class.referrer_of(referred_customer(ref: rep.profile.handle))).to be_nil
  end

  it "stops paying the referrer after 12 a year, but still welcomes the friend" do
    12.times { AccountEvent.record!(user: lena, name: "referral.rewarded", properties: {}) }
    friend = referred_customer
    described_class.on_first_payment!(first_payment(friend))

    expect(Stripe::Customer).not_to have_received(:create_balance_transaction).with("cus_lena", anything)
    expect(Stripe::Customer).to have_received(:create_balance_transaction).with(friend.stripe_id, anything)
  end

  it "credits a referrer who signed up through LevelCode, giving them a thin.ly customer for it" do
    ada = create(:user, signup_product: "levelcode").tap do |user|
      user.update_columns(stripe_id: nil)
      user.profile.update!(handle: "ada", display_name: "Ada")
    end
    allow(Stripe::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_ada"))
    friend = referred_customer(ref: "ada")
    ActionMailer::Base.deliveries.clear

    described_class.on_first_payment!(first_payment(friend))

    expect(ada.reload.stripe_id).to eq("cus_ada")
    expect(Stripe::Customer).to have_received(:create_balance_transaction).with("cus_ada", hash_including(amount: -1_000))
    expect(described_class.summary(ada)).to include(earned_cents: 1_000)
  end

  it "doesn't tell a referrer they earned a credit it couldn't put on a bill" do
    fan = create(:user, onboarding: "fan").tap do |user|
      user.update_columns(stripe_id: nil)
      user.profile.update!(handle: "bo", display_name: "Bo")
    end
    friend = referred_customer(ref: "bo")
    ActionMailer::Base.deliveries.clear

    described_class.on_first_payment!(first_payment(friend))

    expect(Stripe::Customer).to have_received(:create_balance_transaction).once.with(friend.stripe_id, anything)
    expect(described_class.summary(fan)).to include(earned_cents: 0)
    expect(ActionMailer::Base.deliveries.map(&:subject)).to contain_exactly("$10 off your next thin.ly bill, thanks to Bo")
  end

  it "runs from the Stripe webhook on a first payment" do
    friend = referred_customer(stripe_id: "cus_kai")
    friend.thinly_subscription.update_columns(subscription_id: "sub_kai", status: "incomplete")
    metadata = { "name" => "Creator", "links" => "300", "qr_codes" => "300", "brand_pages" => "3", "campaigns" => "10" }
    allow(Stripe::Product).to receive(:retrieve).and_return(double("product", metadata: double(as_json: metadata), name: "Creator"))
    stripe_sub = {
      id: "sub_kai", object: "subscription", customer: "cus_kai", status: "active", cancel_at_period_end: false,
      items: { object: "list", data: [ { object: "subscription_item", quantity: 1,
                                         current_period_start: 1.day.ago.to_i, current_period_end: 29.days.from_now.to_i,
                                         plan: { object: "plan", product: "prod_c", interval: "month", amount: 900 },
                                         price: { object: "price", id: "price_creator", unit_amount: 900, lookup_key: "creator", recurring: { interval: "month" } } } ] }
    }
    event = Stripe::Event.construct_from(id: "evt_ref", object: "event", type: "customer.subscription.updated", data: { object: stripe_sub })
    allow(Stripe::Webhook).to receive(:construct_event).and_return(event)
    # customer.subscription.updated is synced from Stripe's current state; here that is what was delivered.
    allow(Stripe::Subscription).to receive(:retrieve).and_return(event.data.object)

    app = ActionDispatch::Integration::Session.new(Rails.application)
    app.post "/api/v1/webhooks", params: "{}", headers: { "Content-Type" => "application/json", "Stripe-Signature" => "t=1,v1=x" }

    expect(Stripe::Customer).to have_received(:create_balance_transaction).with("cus_lena", anything)
  end
end
