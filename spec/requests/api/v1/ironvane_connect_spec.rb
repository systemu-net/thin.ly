require "rails_helper"

# Exercise the Rails routes and Stripe SDK together, with no network or real
# credentials. Each example creates a synthetic @ironcave in a transaction.
RSpec.describe "IronVane Connect rehearsal", type: :request do
  let(:creator) { create(:user) }
  let(:fan) { create(:user, onboarding: "fan") }
  let(:account) { "acct_test_ironvane" }
  let(:path) { "/api/v1/profiles/ironcave" }
  let(:checkout) { {} }
  let(:session) { { id: "cs_test_ironvane", object: "checkout.session", url: "https://checkout.stripe.com/c/pay/cs_test_ironvane" } }
  let(:merchant) do
    {
      id: account, object: "v2.core.account", livemode: false, requirements: { entries: [] },
      identity: { country: "US" }, defaults: { currency: "usd" },
      configuration: { merchant: { applied: true, capabilities: {
        card_payments: { status: "active" }, stripe_balance: { payouts: { status: "active" } }
      } } }
    }
  end

  before do
    configure_connect_test_accounts
    ENV["SUPPORT_PAYMENTS_ENABLED"] = "true"
    allow(Stripe.config).to receive(:api_key).and_return(StripeAccounts.thinly_key)
    transport = instance_double(Stripe::ConnectionManager)
    allow(Stripe::APIRequestor).to receive(:default_connection_manager).and_return(transport)
    allow(transport).to receive(:execute_request) do |method, url, body:, headers:, query:|
      endpoint = URI(url).path
      expect(headers.fetch("Authorization")).to eq("Bearer sk_test_thinly")
      expect(headers.fetch("Stripe-Account")).to eq(account) if endpoint.start_with?("/v1/")
      result = case [ method, endpoint ]
      when [ :get, "/v2/core/accounts/#{account}" ] then merchant
      when [ :post, "/v1/products" ] then { id: "prod_monthly", object: "product" }
      when [ :post, "/v1/checkout/sessions" ]
        checkout.replace(URI.decode_www_form(body).to_h)
        session
      when [ :get, "/v1/checkout/sessions/#{session[:id]}" ] then session
      when [ :get, "/v1/invoices/in_1" ], [ :get, "/v1/invoices/in_2" ]
        number = endpoint.last
        expect(URI.decode_www_form(query).map(&:last)).to include("payments")
        { id: "in_#{number}", object: "invoice", payments: { object: "list", data: [
          { object: "invoice_payment", status: "paid", payment: { type: "payment_intent", payment_intent: "pi_#{number}" } }
        ] } }
      when [ :get, "/v1/payment_intents/pi_1" ], [ :get, "/v1/payment_intents/pi_2" ]
        number = endpoint.last
        expect(URI.decode_www_form(query).map(&:last)).to include("latest_charge")
        { id: "pi_#{number}", object: "payment_intent", latest_charge: {
          id: "ch_#{number}", object: "charge", payment_intent: "pi_#{number}", amount: 1_000, currency: "usd",
          amount_refunded: number == "1" ? 200 : 0, application_fee_amount: 50
        } }
      else raise "Unexpected Stripe request: #{method} #{endpoint}"
      end
      reply = Net::HTTPOK.new("1.1", "200", "OK")
      allow(reply).to receive(:body).and_return(result.to_json)
      reply
    end

    profile = make_poster(creator, handle: "ironcave")
    profile.enable_feature!(:members)
    creator.create_creator_account!(stripe_account_id: account)
    post "/api/v1/support/connect/refresh", headers: auth_headers(creator)
    expect(response.parsed_body).to include("ready" => true, "payouts_enabled" => true)
    patch "/api/v1/support", headers: auth_headers(creator), as: :json,
          params: { page: { enabled: true, goal_title: "IronVane multiplayer", goal_amount_cents: 50_000 } }
    expect(response.parsed_body).to include("live" => true)
  end

  def raised
    get path
    expect(response.parsed_body).to include("members_live" => true)
    response.parsed_body.dig("support", "goal", "raised_cents")
  end

  def deliver(type, object, **options)
    id = post_connect_event(type, object, account: account, **options)
    expect(response).to have_http_status(:ok)
    id
  end

  def start_support
    post "#{path}/support", params: { quantity: 2 }, as: :json
    expect(response).to have_http_status(:created)
    expect(checkout).to include("mode" => "payment", "line_items[0][price_data][unit_amount]" => "1000",
                                "payment_intent_data[application_fee_amount]" => "50", "metadata[handle]" => "ironcave")
    support = Support.sole
    session.merge!(session_payload(support), mode: "payment")
    support
  end

  def refund(cents)
    { id: "ch_1", object: "charge", amount: 1_000, amount_refunded: cents, refunded: cents == 1_000,
      currency: "usd", payment_intent: session.fetch(:payment_intent), metadata: session.fetch(:metadata) }
  end

  it "keeps a ready profile closed with shared credentials, live keys or no Connect secret" do
    [
      [ "STRIPE_SPLIT", "false" ], [ "STRIPE_SECRET_KEY", "sk_test_levelcode" ],
      [ "STRIPE_SECRET_KEY", "sk_live_other" ], [ "STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET", nil ]
    ].each do |key, value|
      previous = ENV[key]
      ENV[key] = value
      post "#{path}/support", params: { quantity: 2 }, as: :json
      expect(response).to have_http_status(:service_unavailable)
      post "#{path}/memberships", params: { monthly_amount_cents: 1_000 }, headers: auth_headers(fan), as: :json
      expect(response).to have_http_status(:service_unavailable)
      ENV[key] = previous
    end
    expect(checkout).to be_empty
  end

  it "credits $10 once on browser return and signed delivery, then applies cumulative refunds" do
    support = start_support
    post_connect_event("checkout.session.completed", session, account: account, secret: "whsec_plans")
    expect(response).to have_http_status(:bad_request)
    deliver("checkout.session.completed", session, account: "acct_other")
    live_id = deliver("checkout.session.completed", session, livemode: true)
    expect(ProcessedStripeEvent.already_processed?(live_id)).to be(false)
    expect(raised).to eq(0)

    get "#{path}/support/confirm", params: { session_id: session[:id] }
    expect(response.parsed_body["status"]).to eq("paid")
    id = deliver("checkout.session.completed", session)
    deliver("checkout.session.completed", session, id: id)
    expect(raised).to eq(1_000)
    expect(Notification.where(kind: "support.received").count).to eq(1)
    deliver("charge.refunded", refund(400))
    deliver("charge.refunded", refund(200))
    expect(raised).to eq(600)
    deliver("charge.refunded", refund(1_000))
    expect(raised).to eq(0)
    expect(support.reload).to be_refunded
  end

  it "does not let a late checkout restore a fully refunded payment" do
    support = start_support
    deliver("charge.refunded", refund(1_000), account: "acct_other")
    deliver("charge.refunded", refund(1_000).merge(payment_intent: "pi_other"))
    expect(support.reload).to be_pending
    deliver("charge.refunded", refund(1_000))
    deliver("checkout.session.completed", session)
    expect(support.reload).to be_refunded
    expect(raised).to eq(0)
    expect(Notification.where(kind: "support.received")).to be_empty
  end

  it "leaves an early refund retryable when Stripe cannot confirm the payment" do
    support = start_support
    allow(Stripe::Checkout::Session).to receive(:retrieve).and_raise(Stripe::APIConnectionError.new("unavailable"))
    id = post_connect_event("charge.refunded", refund(200), account: account)
    expect(response).to have_http_status(:internal_server_error)
    expect(ProcessedStripeEvent.already_processed?(id)).to be(false)
    expect(support.reload).to be_pending

    allow(Stripe::Checkout::Session).to receive(:retrieve).and_call_original
    deliver("charge.refunded", refund(200), id: id)
    expect(raised).to eq(800)
  end

  { "SUPPORT_PAYMENTS_ENABLED" => "false", "THINLY_BILLING_FROZEN" => "true" }.each do |setting, value|
    context "with #{setting}=#{value}" do
      it "blocks new checkouts but verifies refunds for a checkout already started" do
        support = start_support
        ENV[setting] = value
        post "#{path}/support", params: { quantity: 2 }, as: :json
        expect(response).to have_http_status(:service_unavailable)
        deliver("charge.refunded", refund(1_000))
        expect(support.reload).to be_refunded
      end

      it "verifies the first invoice before Checkout and syncs renewal fees and refunds" do
        membership = create_membership(creator.profile, member: fan, status: "incomplete", amount_cents: 1_000,
                                       stripe_subscription_id: nil, stripe_checkout_session_id: session[:id])
        session.merge!(mode: "subscription", subscription: "sub_1", customer: membership.stripe_customer_id)
        first = invoice_payload(membership, id: "in_1").except(:application_fee_amount)
        first[:parent][:subscription_details] = { subscription: "sub_1", metadata: { kind: "membership", membership_id: membership.id.to_s } }
        ENV[setting] = value
        perform_enqueued_jobs { deliver("invoice.paid", first) }
        expect(membership.reload).to have_attributes(status: "active", stripe_subscription_id: "sub_1", total_paid_cents: 800)
        expect(membership.payments.sole).to have_attributes(fee_cents: 50, refunded_cents: 200)

        renewal = invoice_payload(membership, id: "in_2").except(:application_fee_amount)
        perform_enqueued_jobs { deliver("invoice.paid", renewal) }
        expect(membership.payments.find_by!(stripe_invoice_id: "in_2")).to have_attributes(fee_cents: 50, stripe_payment_intent_id: "pi_2")
        expect(membership.reload.total_paid_cents).to eq(1_800)
      end
    end
  end

  it "leaves early refunds retryable without looking up sessions under unsafe account settings" do
    support = start_support
    ENV["THINLY_BILLING_FROZEN"] = "true"
    expect(Stripe::Checkout::Session).not_to receive(:retrieve)
    [ [ "STRIPE_SPLIT", "false" ], [ "STRIPE_SECRET_KEY", "sk_test_levelcode" ],
      [ "STRIPE_SECRET_KEY", "sk_live_other" ], [ "STRIPE_WEBHOOK_SIGNING_SECRET", SupportPaymentsHelpers::CONNECT_SECRET ] ].each do |key, value|
      previous = ENV[key]
      ENV[key] = value
      id = post_connect_event("charge.refunded", refund(1_000), account: account)
      expect(response).to have_http_status(:internal_server_error)
      expect(ProcessedStripeEvent.already_processed?(id)).to be(false)
      ENV[key] = previous
    end
    expect(support.reload).to be_pending
  end

  it "records a first invoice before Checkout, a monthly renewal, refund and cancellation separately from the goal" do
    post "#{path}/memberships", params: { monthly_amount_cents: 1_000 }, headers: auth_headers(fan), as: :json
    expect(response).to have_http_status(:created)
    expect(checkout).to include("mode" => "subscription", "subscription_data[application_fee_percent]" => "5.0",
                                "line_items[0][price_data][recurring][interval]" => "month",
                                "line_items[0][price_data][unit_amount]" => "1000")
    membership = Membership.sole
    expect(membership).not_to be_current
    metadata = { kind: "membership", membership_id: membership.id.to_s, handle: "ironcave" }
    session.merge!(mode: "subscription", subscription: "sub_1", customer: "cus_1", payment_status: "paid",
                   status: "complete", metadata: metadata)
    first = invoice_payload(membership, id: "in_1").except(:application_fee_amount)
    first[:parent][:subscription_details] = { subscription: "sub_1", metadata: metadata }
    deliver("invoice.paid", first, account: "acct_other")
    other = first.deep_dup
    other[:parent][:subscription_details][:subscription] = "sub_other"
    deliver("invoice.paid", other)
    expect(membership.reload).not_to be_current
    expect(membership.stripe_subscription_id).to be_nil
    deliver("charge.refunded", { id: "ch_1", object: "charge", payment_intent: "pi_1", amount_refunded: 200 })
    perform_enqueued_jobs { deliver("invoice.paid", first) }
    deliver("invoice.payment_succeeded", first)
    deliver("checkout.session.completed", session)
    expect(membership.reload).to have_attributes(status: "active", total_paid_cents: 800)
    expect(membership.payments.sole).to have_attributes(fee_cents: 50, stripe_payment_intent_id: "pi_1", refunded_cents: 200)

    renewal = invoice_payload(membership, id: "in_2").except(:application_fee_amount)
    deliver("invoice.payment_failed", renewal.merge(amount_paid: 0))
    deliver("invoice.paid", first)
    expect(membership.reload.status).to eq("past_due")
    deliver("invoice_payment.paid", { id: "inpay_2", object: "invoice_payment", invoice: "in_2",
                                      payment: { type: "payment_intent", payment_intent: "pi_2" } })
    perform_enqueued_jobs { deliver("invoice.paid", renewal) }
    deliver("invoice.payment_succeeded", renewal)
    deliver("invoice.payment_failed", renewal.merge(amount_paid: 0))
    expect(membership.reload).to have_attributes(status: "active", total_paid_cents: 1_800)
    charge = { id: "ch_2", object: "charge", payment_intent: "pi_2", amount_refunded: 1_000 }
    deliver("charge.refunded", charge, account: "acct_other")
    expect(membership.reload.total_paid_cents).to eq(1_800)
    deliver("charge.refunded", charge)
    deliver("charge.refunded", charge.merge(amount_refunded: 300))
    payment = membership.payments.find_by!(stripe_invoice_id: "in_2")
    MembershipChargeSyncJob.perform_now(payment.id, "acct_other")
    MembershipChargeSyncJob.perform_now(payment.id, account)
    expect(payment.reload).to have_attributes(fee_cents: 50, refunded_cents: 1_000)
    expect(membership.reload.total_paid_cents).to eq(800)
    expect(raised).to eq(0)
    get path, headers: auth_headers(fan)
    expect(response.parsed_body.dig("membership", "status")).to eq("active")
    deliver("customer.subscription.deleted", subscription_payload(membership, status: "canceled"))
    deliver("customer.subscription.updated", subscription_payload(membership, status: "active"))
    get path, headers: auth_headers(fan)
    expect(response.parsed_body.fetch("membership")).to be_nil
    get "/api/v1/members", headers: auth_headers(creator)
    expect(response.parsed_body["totals"]).to include("members" => 0, "monthly_cents" => 0, "paid_cents" => 800)
  end

  it "can restore a temporarily unpaid subscription without reopening a final cancellation" do
    membership = create_membership(creator.profile, member: fan)
    deliver("customer.subscription.updated", subscription_payload(membership, status: "unpaid"))
    expect(membership.reload).not_to be_current
    deliver("customer.subscription.updated", subscription_payload(membership, status: "active"))
    deliver("customer.subscription.created", subscription_payload(membership, status: "incomplete"))
    expect(membership.reload).to be_current
  end
end
