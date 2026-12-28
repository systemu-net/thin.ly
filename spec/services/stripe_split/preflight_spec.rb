require "rails_helper"

RSpec.describe StripeSplit::Setup do
  let(:out) { StringIO.new }
  let(:target) { { api_key: "sk_test_thinly" } }
  let(:prices) do
    PlanCatalog::PRICES.flat_map do |tier, intervals|
      intervals.map do |interval, amount|
        Stripe::Price.construct_from(
          product: { active: true }, lookup_key: PlanCatalog.lookup_key(tier, interval),
          unit_amount: amount, currency: "usd", recurring: { interval: interval, interval_count: 1 }
        )
      end
    end
  end
  let(:portal) do
    Stripe::BillingPortal::Configuration.construct_from(
      id: "bpc_new", metadata: { created_by: StripeSplit::CREATED_BY }, features: StripeSplit::Catalog::PORTAL_FEATURES
    )
  end
  let(:endpoints) do
    { "" => StripeSplit::PLAN_EVENTS, "/connect" => StripeSplit::CONNECT_EVENTS }.map do |suffix, events|
      Stripe::WebhookEndpoint.construct_from(
        url: "https://thin.ly/api/v1/webhooks#{suffix}", enabled_events: events,
        api_version: described_class.webhook_version, status: "enabled"
      )
    end
  end

  def list(data)
    Stripe::ListObject.construct_from(object: "list", data: data, has_more: false, url: "/v1/x")
  end

  def preflight
    described_class.check(preflight: true, out: out)
  end

  before do
    ENV["STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = target[:api_key]
    ENV["WEBHOOK_BASE_URL"] = "https://thin.ly/"
    allow(Stripe::Account).to receive(:retrieve) do |_id, opts|
      Stripe::Account.construct_from(id: opts == target ? "acct_thinly" : "acct_levelcode")
    end
    allow(Stripe::Price).to receive(:list).with(hash_including(active: true), target) { list(prices) }
    allow(Stripe::BillingPortal::Configuration).to receive(:list).with(hash_including(active: true), target) { list([ portal ]) }
    allow(Stripe::WebhookEndpoint).to receive(:list).with(anything, target) { list(endpoints) }
  end

  it "checks all plan prices and the portal and webhooks on the staged account without writing" do
    expect(Stripe::WebhookEndpoint).not_to receive(:create)
    expect(preflight).to be(true)
    expect(out.string).to include("Connected accounts", "Your account", "staged thin.ly")
    expect(out.string).not_to include("sk_test_")
  end

  it "fails on a price that does not match the public offer" do
    prices.last.unit_amount = 1
    expect(preflight).to be(false)
    expect(out.string).to include("business_year")
  end

  it "requires a separate Connect secret and the new portal after the switch" do
    ENV["STRIPE_SPLIT"] = "true"
    ENV["THINLY_BILLING_FROZEN"] = "true"
    ENV["LEVELCODE_STRIPE_SECRET_KEY"] = ENV["STRIPE_SECRET_KEY"]
    ENV["STRIPE_SECRET_KEY"] = target[:api_key]
    ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_thinly"
    ENV["LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_other"
    expect(preflight).to be(false)
    ENV["STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET"] = "whsec_connect"
    expect(preflight).to be(false)
    expect(out.string).to include("STRIPE_PORTAL_CONFIGURATION")
    ENV["STRIPE_PORTAL_CONFIGURATION"] = portal.id
    expect(preflight).to be(true)
    expect(out.string).not_to include("whsec_")
  end

  it "fails on missing, disabled, duplicated or misconfigured endpoints" do
    connect = endpoints.pop
    expect(preflight).to be(false)
    endpoints.push(connect, connect)
    expect(preflight).to be(false)
    endpoints.pop
    connect.status = "disabled"
    expect(preflight).to be(false)
    connect.status = "enabled"
    connect.enabled_events = [ "account.updated" ]
    expect(preflight).to be(false)
    expect(out.string).to include("Missing webhook", "Duplicate", "disabled", "charge.refunded")
  end

  it "creates only the missing endpoint, with Connect scope, without logging its secret" do
    endpoints.pop
    expect(Stripe::WebhookEndpoint).to receive(:create)
      .with(hash_including(url: "https://thin.ly/api/v1/webhooks/connect", connect: true, enabled_events: StripeSplit::CONNECT_EVENTS), target)
      .and_return(Stripe::WebhookEndpoint.construct_from(secret: "whsec_secret"))
    described_class.create_endpoints(apply: true, out: out)
    expect(out.string).to include("STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET")
    expect(out.string).not_to include("whsec_secret")
  end
end
