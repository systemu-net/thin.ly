# Shared setup for specs that exercise thin.ly Support. Nothing here reaches
# Stripe: Stripe objects are built offline with `construct_from`, and every
# Stripe class method a spec needs is stubbed.
module SupportPaymentsHelpers
  CONNECT_SECRET = "whsec_connect_test".freeze

  def enable_support_payments
    allow(SupportPayments).to receive(:enabled?).and_return(true)
  end

  def configure_connect_test_accounts
    ENV.update("STRIPE_SPLIT" => "true",
               "STRIPE_SECRET_KEY" => "sk_test_thinly", "LEVELCODE_STRIPE_SECRET_KEY" => "sk_test_levelcode",
               "STRIPE_WEBHOOK_SIGNING_SECRET" => "whsec_plans", "LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET" => "whsec_levelcode",
               "STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET" => CONNECT_SECRET)
    StripeAccounts.verify!
  end

  # A creator whose Stripe account can take payments and whose page is on.
  def make_creator_ready(user, handle: nil, **page_attributes)
    user.profile.update!(handle: handle) if handle
    CreatorAccount.create!(
      user: user, stripe_account_id: "acct_test_#{user.id}", charges_enabled: true, payouts_enabled: true,
      details_submitted: true, country: "US", default_currency: "USD"
    )
    user.profile.create_support_page!({ enabled: true }.merge(page_attributes))
  end

  # Stripe::Checkout::Session.create, recording what it was asked for.
  def stub_checkout_session_create
    @checkout_calls = []
    allow(Stripe::Checkout::Session).to receive(:create) do |params, options|
      @checkout_calls << { params: params, options: options }
      id = "cs_test_#{@checkout_calls.size}_#{SecureRandom.hex(4)}"
      Stripe::Checkout::Session.construct_from(id: id, url: "https://checkout.stripe.com/c/pay/#{id}")
    end
  end

  def last_checkout = @checkout_calls.last

  # The Checkout Session for `support`, as Stripe would report it once paid.
  def stripe_session_for(support, **overrides)
    Stripe::Checkout::Session.construct_from({
      id: support.stripe_checkout_session_id,
      status: "complete",
      payment_status: "paid",
      amount_total: support.amount_cents,
      currency: support.currency.downcase,
      payment_intent: "pi_test_#{support.id}",
      metadata: { kind: "support", support_id: support.id.to_s },
      customer_details: { email: "Fan@Example.com" }
    }.merge(overrides))
  end

  # A pending support with a session, as left behind by a started checkout.
  def create_pending_support(page, amount_cents: 1_500, quantity: 3, **attributes)
    Support.create!({
      support_page: page, profile: page.profile, user: page.profile.user,
      amount_cents: amount_cents, currency: page.currency, quantity: quantity,
      platform_fee_cents: SupportPayments.fee_cents(amount_cents, PlanEntitlements.support_fee(page.profile.user)[:bps]),
      stripe_checkout_session_id: "cs_test_#{SecureRandom.hex(6)}"
    }.merge(attributes))
  end

  def create_paid_support(page, **attributes)
    support = create_pending_support(page, **attributes.except(:paid_at))
    support.mark_paid!(stripe_session_for(support))
    support.update_columns(paid_at: attributes[:paid_at]) if attributes[:paid_at]
    support.reload
  end

  # POSTs `event` to the Connect webhook with a genuine Stripe signature for
  # CONNECT_SECRET, so the real verification code runs.
  def post_connect_event(type, object, account:, id: "evt_#{SecureRandom.hex(8)}", secret: CONNECT_SECRET, livemode: false)
    payload = { id: id, object: "event", type: type, account: account, livemode: livemode, data: { object: object } }.to_json
    timestamp = Time.now.to_i
    signature = OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp}.#{payload}")
    post "/api/v1/webhooks/connect", params: payload,
         headers: { "CONTENT_TYPE" => "application/json", "Stripe-Signature" => "t=#{timestamp},v1=#{signature}" }
    id
  end

  def session_payload(support, **overrides)
    stripe_session_for(support, **overrides).to_hash
  end
end

RSpec.configure do |config|
  config.include SupportPaymentsHelpers
end
