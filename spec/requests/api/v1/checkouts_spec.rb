require "rails_helper"

# rubocop:disable Metrics/BlockLength
RSpec.describe "Api::V1::Checkouts", type: :request do
  CHECKOUT_URL = "/api/v1/checkouts"

  let(:stripe_customer_id) { "cus_test123" }
  let(:user) { create(:user, stripe_id: stripe_customer_id) }
  let(:subscription) { user.subscriptions.first! }
  let(:plan) { subscription.plan }

  let(:creator_price_id)  { "price_creator_monthly" }
  let(:business_price_id) { "price_business_monthly" }

  let(:creator_price) do
    double("Stripe::Price",
           id: creator_price_id,
           unit_amount: 900,
           lookup_key: "creator_monthly")
  end

  let(:business_price) do
    double("Stripe::Price",
           id: business_price_id,
           unit_amount: 2900,
           lookup_key: "business_monthly")
  end

  before do
    allow(Stripe::Customer).to receive(:create).and_return(double(id: stripe_customer_id))
  end

  # ─── Helpers ──────────────────────────────────────────────────────────────

  def stub_price_list(price)
    allow(Stripe::Price).to receive(:list).and_return(
      double("price_list", data: [ price ])
    )
  end

  def stub_price_list_empty
    allow(Stripe::Price).to receive(:list).and_return(
      double("price_list", data: [])
    )
  end

  # ─── Tests ────────────────────────────────────────────────────────────────

  describe "POST /api/v1/checkouts" do
    context "when the user is not authenticated" do
      it "returns unauthorized" do
        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when the lookup key resolves no price" do
      before do
        sign_in(user)
        stub_price_list_empty
      end

      it "returns 404" do
        post CHECKOUT_URL, params: { lookup_key: "nonexistent_plan" }
        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body).to include("error")
      end
    end

    # ── First-time purchase (Free → Creator) ────────────────────────────────

    context "when the user has no active Stripe subscription (free tier)" do
      let(:checkout_session) { double("Stripe::Checkout::Session", url: "https://checkout.stripe.com/session123") }

      before do
        sign_in(user)
        stub_price_list(creator_price)
        # subscription exists but has no subscription_id (free tier)
        subscription.update_columns(subscription_id: nil, status: nil)
        allow(Stripe::Checkout::Session).to receive(:create).and_return(checkout_session)
      end

      it "creates a checkout session and returns the URL" do
        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["url"]).to eq("https://checkout.stripe.com/session123")
      end

      it "calls Stripe::Checkout::Session.create with correct params" do
        expect(Stripe::Checkout::Session).to receive(:create).with(
          hash_including(
            customer: stripe_customer_id,
            mode: "subscription",
            client_reference_id: user.id
          )
        ).and_return(checkout_session)

        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }
      end
    end

    # ── Same plan purchase blocked ──────────────────────────────────────────

    context "when the user tries to buy the same plan they already have" do
      let(:stripe_sub) do
        current_price = double("current_price", id: creator_price_id, unit_amount: 900)
        item = double("item", price: current_price, id: "si_item123")
        double("Stripe::Subscription",
               id: "sub_existing",
               items: double("items", data: [ item ]),
               status: "active")
      end

      before do
        sign_in(user)
        stub_price_list(creator_price)
        subscription.update_columns(subscription_id: "sub_existing", status: "active")
        allow(Stripe::Subscription).to receive(:retrieve).with("sub_existing").and_return(stripe_sub)
      end

      it "returns 422 with an error message" do
        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["error"]).to eq("You are already subscribed to this plan")
      end

      it "does not create a new checkout session" do
        expect(Stripe::Checkout::Session).not_to receive(:create)
        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }
      end
    end

    # ── Upgrade (Creator → Business) ────────────────────────────────────────

    context "when the user upgrades from Creator to Business" do
      let(:stripe_sub) do
        current_price = double("current_price", id: creator_price_id, unit_amount: 900)
        item = double("item", price: current_price, id: "si_item123")
        double("Stripe::Subscription",
               id: "sub_existing",
               items: double("items", data: [ item ]),
               status: "active")
      end

      let(:updated_sub) { double("Stripe::Subscription") }

      before do
        sign_in(user)
        stub_price_list(business_price)
        subscription.update_columns(subscription_id: "sub_existing", status: "active")
        allow(Stripe::Subscription).to receive(:retrieve).with("sub_existing").and_return(stripe_sub)
        allow(Stripe::Subscription).to receive(:update).and_return(updated_sub)
      end

      it "returns plan_changed with upgrade type" do
        post CHECKOUT_URL, params: { lookup_key: "business_monthly" }

        expect(response).to have_http_status(:ok)
        body = response.parsed_body
        expect(body["status"]).to eq("plan_changed")
        expect(body["change_type"]).to eq("upgraded")
      end

      it "includes a message about immediate effect" do
        post CHECKOUT_URL, params: { lookup_key: "business_monthly" }

        body = response.parsed_body
        expect(body["message"]).to include("upgraded")
      end

      # The difference is invoiced at once, and the bigger plan applies only once
      # that invoice is paid: nobody gets it before paying for it.
      it "charges the difference now and applies the upgrade only once paid" do
        expect(Stripe::Subscription).to receive(:update).with(
          "sub_existing",
          hash_including(
            proration_behavior: "always_invoice",
            payment_behavior: "pending_if_incomplete",
            items: [ hash_including(price: business_price_id) ]
          )
        ).and_return(updated_sub)

        post CHECKOUT_URL, params: { lookup_key: "business_monthly" }
      end

      context "when the card needs confirming" do
        let(:updated_sub) do
          Stripe::Subscription.construct_from(
            id: "sub_existing", pending_update: { expires_at: 1.day.from_now.to_i },
            latest_invoice: { id: "in_1", hosted_invoice_url: "https://invoice.stripe.com/i/acct/in_1" }
          )
        end

        it "sends them to the invoice instead of showing the new plan" do
          post CHECKOUT_URL, params: { lookup_key: "business_monthly" }

          body = response.parsed_body
          expect(body).to include("status" => "payment_pending", "url" => "https://invoice.stripe.com/i/acct/in_1")
          expect(body["message"]).to include("Confirm the payment")
        end
      end
    end

    # A monthly and a yearly price compare per month: $99 a month to $288 a
    # year costs less, so it's a downgrade, credited rather than charged now.
    context "when the user moves from an expensive monthly plan to a cheaper yearly one" do
      let(:stripe_sub) do
        current_price = Stripe::Price.construct_from(id: "price_big_monthly", unit_amount: 9_900, recurring: { interval: "month" })
        Stripe::Subscription.construct_from(
          id: "sub_existing", status: "active",
          items: { object: "list", data: [ { id: "si_item123", price: current_price.to_hash, quantity: 1 } ] }
        )
      end
      let(:yearly_price) do
        Stripe::Price.construct_from(id: "price_creator_year", unit_amount: 28_800, lookup_key: "creator_year",
                                     recurring: { interval: "year" })
      end

      before do
        sign_in(user)
        stub_price_list(yearly_price)
        subscription.update_columns(subscription_id: "sub_existing", status: "active")
        allow(Stripe::Subscription).to receive(:retrieve).with("sub_existing").and_return(stripe_sub)
        allow(Stripe::Subscription).to receive(:update).and_return(double("Stripe::Subscription"))
      end

      it "reports a downgrade and credits the rest" do
        post CHECKOUT_URL, params: { lookup_key: "creator_year" }

        expect(response.parsed_body["change_type"]).to eq("downgraded")
        expect(Stripe::Subscription).to have_received(:update)
          .with("sub_existing", hash_including(proration_behavior: "create_prorations"))
      end
    end

    # ── Downgrade (Business → Creator) ──────────────────────────────────────

    context "when the user downgrades from Business to Creator" do
      let(:stripe_sub) do
        current_price = double("current_price", id: business_price_id, unit_amount: 2900)
        item = double("item", price: current_price, id: "si_item123")
        double("Stripe::Subscription",
               id: "sub_existing",
               items: double("items", data: [ item ]),
               status: "active")
      end

      let(:updated_sub) { double("Stripe::Subscription") }

      before do
        sign_in(user)
        stub_price_list(creator_price)
        subscription.update_columns(subscription_id: "sub_existing", status: "active")
        allow(Stripe::Subscription).to receive(:retrieve).with("sub_existing").and_return(stripe_sub)
        allow(Stripe::Subscription).to receive(:update).and_return(updated_sub)
      end

      it "returns plan_changed with downgrade type" do
        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }

        expect(response).to have_http_status(:ok)
        body = response.parsed_body
        expect(body["status"]).to eq("plan_changed")
        expect(body["change_type"]).to eq("downgraded")
      end

      # A downgrade used to swap the price with no credit at all while the page
      # promised "end of billing period": the customer lost the bigger plan at
      # once and kept paying for it. Now Stripe credits the unused part.
      it "credits the unused part of the old plan" do
        expect(Stripe::Subscription).to receive(:update).with(
          "sub_existing",
          hash_including(
            proration_behavior: "create_prorations",
            payment_behavior: "allow_incomplete",
            items: [ hash_including(price: creator_price_id) ]
          )
        ).and_return(updated_sub)

        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }
      end

      it "says so in plain words" do
        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }

        body = response.parsed_body
        expect(body["message"]).to eq("Your plan has changed. The unused part of your old plan is credited to your next invoice.")
      end
    end

    # ── Stripe API error ────────────────────────────────────────────────────

    context "when Stripe raises an error" do
      before do
        sign_in(user)
        stub_price_list(creator_price)
        subscription.update_columns(subscription_id: nil, status: nil)
        allow(Stripe::Checkout::Session).to receive(:create)
          .and_raise(Stripe::InvalidRequestError.new("Invalid price", "price"))
      end

      it "returns 400 with the error message" do
        post CHECKOUT_URL, params: { lookup_key: "creator_monthly" }

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["error"]).to include("Invalid price")
      end
    end
  end

  # ─── Success / Cancel redirects ─────────────────────────────────────────

  describe "GET /api/v1/checkouts/success" do
    it "redirects to root path" do
      get "/api/v1/checkouts/success"
      expect(response).to have_http_status(:redirect)
    end
  end

  describe "GET /api/v1/checkouts/cancel" do
    it "redirects to pricing page" do
      get "/api/v1/checkouts/cancel"
      expect(response).to redirect_to("/plans")
    end
  end
end
# rubocop:enable Metrics/BlockLength
