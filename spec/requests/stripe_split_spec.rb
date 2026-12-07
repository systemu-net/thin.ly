require "rails_helper"

# The separation of thin.ly's and LevelCode's Stripe accounts as the app sees
# it: which handlers an event reaches, LevelCode's own endpoint, the billing
# freeze during the cutover, and each checkout selling only its own plans.
# rubocop:disable Metrics/BlockLength
RSpec.describe "Stripe accounts split", type: :request do
  let(:thinly_secret) { "whsec_thinly" }
  let(:levelcode_secret) { "whsec_levelcode" }

  def customer_updated_event(id: "evt_#{SecureRandom.hex(6)}")
    object = Stripe::Customer.construct_from(id: "cus_nobody", invoice_settings: {})
    double("Stripe::Event", id: id, type: "customer.updated", account: nil, data: double(object: object))
  end

  # Stripe signs with one account's secret; only that secret verifies.
  def signed_by(secret, event)
    allow(Stripe::Webhook).to receive(:construct_event) do |_payload, _header, tried|
      raise Stripe::SignatureVerificationError.new("bad signature", "header") unless tried == secret

      event
    end
  end

  def deliver(path = "/api/v1/webhooks")
    post path, params: "{}", headers: { "Content-Type" => "application/json", "Stripe-Signature" => "t=1,v1=x" }
  end

  def split!
    ENV["STRIPE_SPLIT"] = "true"
    ENV["STRIPE_SECRET_KEY"] = "sk_test_thinly"
    ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = thinly_secret
    ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    ENV["LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET"] = levelcode_secret
  end

  before do
    allow(Levelcode::WebhookSync).to receive(:call)
    allow_any_instance_of(Api::V1::WebhooksController).to receive(:handle_customer_updated)
  end

  describe "POST /api/v1/webhooks" do
    context "before the split" do
      before { ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = thinly_secret }

      it "runs LevelCode's wallet sync and thin.ly's handlers, as it always has" do
        event = customer_updated_event
        signed_by(thinly_secret, event)
        expect_any_instance_of(Api::V1::WebhooksController).to receive(:handle_customer_updated)

        deliver

        expect(response).to have_http_status(:ok)
        expect(Levelcode::WebhookSync).to have_received(:call).with(event)
      end
    end

    context "after the split" do
      before { split! }

      it "hands an event signed by thin.ly's account to thin.ly's handlers only" do
        signed_by(thinly_secret, customer_updated_event)
        expect_any_instance_of(Api::V1::WebhooksController).to receive(:handle_customer_updated)

        deliver

        expect(response).to have_http_status(:ok)
        expect(Levelcode::WebhookSync).not_to have_received(:call)
      end

      it "hands an event signed by LevelCode's account to LevelCode only, never to thin.ly's handlers" do
        event = customer_updated_event
        signed_by(levelcode_secret, event)
        expect_any_instance_of(Api::V1::WebhooksController).not_to receive(:handle_customer_updated)

        deliver

        expect(response).to have_http_status(:ok)
        expect(Levelcode::WebhookSync).to have_received(:call).with(event)
        expect(ProcessedStripeEvent.exists?(stripe_event_id: event.id)).to be(true)
      end

      it "asks Stripe to retry a LevelCode event whose wallet sync failed, releasing its claim" do
        event = customer_updated_event
        signed_by(levelcode_secret, event)
        allow(Levelcode::WebhookSync).to receive(:call).and_raise(ActiveRecord::ConnectionTimeoutError)

        deliver

        expect(response).to have_http_status(:internal_server_error)
        expect(ProcessedStripeEvent.exists?(stripe_event_id: event.id)).to be(false)
      end

      it "rejects an event neither account signed" do
        signed_by("whsec_someone_else", customer_updated_event)
        deliver
        expect(response).to have_http_status(:bad_request)
      end
    end
  end

  describe "POST /api/levelcode/v1/stripe_webhooks" do
    let(:path) { "/api/levelcode/v1/stripe_webhooks" }

    it "leaves events alone before the split, when thin.ly's endpoint handles them" do
      event = customer_updated_event
      signed_by(levelcode_secret, event)

      deliver(path)

      expect(response).to have_http_status(:ok)
      expect(Levelcode::WebhookSync).not_to have_received(:call)
      expect(ProcessedStripeEvent.exists?(stripe_event_id: event.id)).to be(false)
    end

    context "after the split" do
      before { split! }

      it "runs LevelCode's wallet sync for an event its account signed" do
        event = customer_updated_event
        signed_by(levelcode_secret, event)

        deliver(path)

        expect(response).to have_http_status(:ok)
        expect(Levelcode::WebhookSync).to have_received(:call).with(event)
      end

      it "rejects an event thin.ly's account signed" do
        signed_by(thinly_secret, customer_updated_event)
        deliver(path)
        expect(response).to have_http_status(:bad_request)
        expect(Levelcode::WebhookSync).not_to have_received(:call)
      end
    end
  end

  describe "billing freeze" do
    let(:user) { create(:user, stripe_id: "cus_test123") }

    before { ENV["THINLY_BILLING_FROZEN"] = "true" }

    it "holds a new checkout" do
      expect(Stripe::Price).not_to receive(:list)
      post "/api/v1/checkouts", params: { lookup_key: "creator" }, headers: auth_headers(user)

      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body).to include("message" => StripeAccounts::FROZEN_MESSAGE, "code" => "billing_frozen")
    end

    it "holds the billing portal" do
      expect(Stripe::BillingPortal::Session).not_to receive(:create)
      post "/api/v1/billings", headers: auth_headers(user)
      expect(response).to have_http_status(:service_unavailable)
    end

    it "holds a cancellation, but still shows the cancel options" do
      expect(Stripe::Subscription).not_to receive(:update)
      post "/api/v1/subscription/cancel", params: { reason: "too_expensive" }, headers: auth_headers(user), as: :json
      expect(response).to have_http_status(:service_unavailable)

      get "/api/v1/subscription/cancel_options", headers: auth_headers(user)
      expect(response).not_to have_http_status(:service_unavailable)
    end
  end

  describe "each checkout sells only its own product's plans" do
    let(:user) { create(:user, stripe_id: "cus_test123") }

    it "thin.ly's checkout refuses a LevelCode plan" do
      expect(Stripe::Price).not_to receive(:list)
      post "/api/v1/checkouts", params: { lookup_key: "orbits_pro" }, headers: auth_headers(user)
      expect(response).to have_http_status(:not_found)
    end

    it "LevelCode's checkout refuses a thin.ly plan" do
      allow_any_instance_of(Api::Levelcode::V1::BaseController).to receive(:authenticate_levelcode!).and_return(true)
      allow_any_instance_of(Api::Levelcode::V1::BaseController).to receive(:current_user).and_return(user)
      expect(Stripe::Price).not_to receive(:list)

      post "/api/levelcode/v1/checkouts", params: { lookup_key: "creator" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body.dig("error", "code")).to eq("plan_not_found")
    end
  end

  describe "LevelCode's calls after the split" do
    let(:user) { create(:user, stripe_id: "cus_shared") }

    before { split! }

    it "go to LevelCode's account, with LevelCode's own customer" do
      user.update_columns(levelcode_stripe_id: "cus_levelcode")
      allow_any_instance_of(Api::Levelcode::V1::BaseController).to receive(:authenticate_levelcode!).and_return(true)
      allow_any_instance_of(Api::Levelcode::V1::BaseController).to receive(:current_user).and_return(user)
      allow(Stripe::BillingPortal::Session).to receive(:create).and_return(double(url: "https://billing.stripe.com/p"))

      post "/api/levelcode/v1/billings"

      expect(Stripe::BillingPortal::Session).to have_received(:create)
        .with(hash_including(customer: "cus_levelcode"), { api_key: "sk_test_levelcode" })
    end

    it "make LevelCode's own customer for someone who has none" do
      allow(Stripe::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_new_levelcode"))

      expect(Levelcode::StripeCustomer.ensure!(user)).to eq("cus_new_levelcode")
      expect(Stripe::Customer).to have_received(:create)
        .with(hash_including(email: user.email), { api_key: "sk_test_levelcode" })
      expect(user.reload.levelcode_stripe_id).to eq("cus_new_levelcode")
      expect(user.stripe_id).to eq("cus_shared")
    end
  end
end
# rubocop:enable Metrics/BlockLength
