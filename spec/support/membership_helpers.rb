# Shared setup for membership specs (CREATOR_PAGES.md, phase 3). Nothing
# reaches Stripe: every Stripe call a spec needs is stubbed here, and webhook
# payloads are built in the shape API version 2026-01-28.clover sends.
module MembershipHelpers
  # A creator who can take members: Stripe ready, page on, posts and members on.
  def make_members_creator(user = create(:user), handle: "maria")
    enable_support_payments
    profile = make_poster(user, handle: handle)
    profile.enable_feature!(:members)
    make_creator_ready(user)
    profile.reload
  end

  def create_tier(profile, name: "Inner circle", price_cents: 500, interval: "month", **attributes)
    profile.membership_tiers.create!({ name: name, price_cents: price_cents, interval: interval, currency: "USD" }.merge(attributes))
  end

  def create_membership(profile, member: create(:user, onboarding: "fan"), tier: nil, status: "active", **attributes)
    profile.memberships.create!({
      member: member, tier: tier, kind: tier ? "tier" : "monthly", status: status,
      amount_cents: tier&.price_cents || 700, currency: "USD", interval: tier&.interval || "month",
      stripe_subscription_id: "sub_#{SecureRandom.hex(6)}", stripe_customer_id: "cus_#{SecureRandom.hex(6)}",
      started_at: (status == "incomplete" ? nil : 1.day.ago)
    }.merge(attributes))
  end

  def account_of(profile) = profile.user.creator_account.stripe_account_id

  # Stripe::Product/Price/Checkout::Session.create, recording what was asked.
  def stub_membership_stripe
    @stripe_calls = Hash.new { |hash, key| hash[key] = [] }
    allow(Stripe::Product).to receive(:create) do |params, options|
      @stripe_calls[:product] << { params: params, options: options }
      Stripe::Product.construct_from(id: "prod_#{@stripe_calls[:product].size}")
    end
    allow(Stripe::Price).to receive(:create) do |params, options|
      @stripe_calls[:price] << { params: params, options: options }
      Stripe::Price.construct_from(id: "price_#{@stripe_calls[:price].size}")
    end
    allow(Stripe::Price).to receive(:update) { |id, params, options| @stripe_calls[:price_update] << { id: id, params: params, options: options } }
    allow(Stripe::Checkout::Session).to receive(:create) do |params, options|
      @stripe_calls[:checkout] << { params: params, options: options }
      id = "cs_test_#{@stripe_calls[:checkout].size}"
      Stripe::Checkout::Session.construct_from(id: id, url: "https://checkout.stripe.com/c/pay/#{id}")
    end
  end

  def stripe_calls = @stripe_calls

  def subscription_payload(membership, status: "active", cancel_at_period_end: false, period_end: 1.month.from_now)
    {
      id: membership.stripe_subscription_id, object: "subscription", status: status, customer: membership.stripe_customer_id,
      cancel_at_period_end: cancel_at_period_end,
      metadata: { kind: "membership", membership_id: membership.id.to_s },
      items: { object: "list", data: [ { id: "si_1", object: "subscription_item", current_period_end: period_end.to_i } ] }
    }
  end

  def invoice_payload(membership, id: "in_#{SecureRandom.hex(6)}", amount_paid: membership.amount_cents, fee: 25)
    {
      id: id, object: "invoice", amount_paid: amount_paid, application_fee_amount: fee, currency: "usd",
      status_transitions: { paid_at: Time.current.to_i },
      parent: { type: "subscription_details", subscription_details: { subscription: membership.stripe_subscription_id } }
    }
  end

  # Photos live on disk in specs that move them between public and private.
  def with_media_files(*assets)
    assets.flatten.each do |asset|
      asset.variants.each_value { |variant| MediaStorage.backend.write(variant["key"], "webp-bytes-#{variant['key']}") }
    end
  end
end

RSpec.configure do |config|
  config.include MembershipHelpers
end
