module Api
  module V1
    class CheckoutsController < ApplicationController
      include ThinlyBillingFreeze

      before_action :authenticate_user!, only: %i[create]
      before_action :refuse_while_billing_frozen, only: %i[create]
      skip_before_action :verify_authenticity_token, only: [ :create ]

      def create
        lookup_key = params["lookup_key"]
        # thin.ly's own plans only: a LevelCode price bought here would belong to no one.
        if ::Levelcode.plan(lookup_key.to_s)
          return render json: { error: "Plan not found for lookup key: #{lookup_key}" }, status: :not_found
        end

        prices = Stripe::Price.list(
          lookup_keys: [ lookup_key ],
          expand: [ "data.product" ]
        )

        new_price = prices.data[0]
        return render json: { error: "Plan not found for lookup key: #{lookup_key}" }, status: :not_found unless new_price

        subscription = current_user.thinly_subscription
        active_stripe_sub = subscription&.subscription_id

        # ── User already has an active Stripe subscription → upgrade / downgrade ──
        if active_stripe_sub.present? && subscription&.status&.in?(%w[active trialing past_due])
          handle_plan_change(subscription, active_stripe_sub, new_price)
        else
          # ── First purchase: create a Checkout Session ──
          create_checkout_session(new_price)
        end
      rescue Stripe::StripeError => e
        render json: { error: e.message }, status: :bad_request
      end

      def success
        redirect_to root_path, allow_other_host: true
      end

      def cancel
        redirect_to "/plans", allow_other_host: true
      end

      private

      # An upgrade is charged now and applies once paid; a downgrade switches now
      # and credits the rest (PlanSwitch). The webhook
      # (customer.subscription.updated / invoice.paid) handles all state changes.
      def handle_plan_change(_subscription, active_stripe_sub, new_price)
        result = PlanSwitch.call(active_stripe_sub, new_price)
        case result.change
        when :same
          render json: { error: "You are already subscribed to this plan" }, status: :unprocessable_content
        when :pending
          # The card needs confirming. The page sends them to the invoice (`url`)
          # rather than showing the new plan, which starts once it's paid.
          render json: {
            status: "payment_pending",
            change_type: "pending",
            url: result.invoice_url,
            message: "Confirm the payment to finish your upgrade. Your new plan starts as soon as it's paid."
          }.compact, status: :ok
        else
          render json: {
            status: "plan_changed",
            change_type: result.change.to_s,
            message: result.change == :upgraded ?
              "Your plan has been upgraded. New limits are effective immediately." :
              "Your plan has changed. The unused part of your old plan is credited to your next invoice."
          }, status: :ok
        end
      end

      def create_checkout_session(price)
        session = Stripe::Checkout::Session.create(
          customer: StripeAccounts.ensure_thinly_customer!(current_user),
          mode: "subscription",
          client_reference_id: current_user.id,
          line_items: [ {
            quantity: 1,
            price: price.id
          } ],
          success_url: api_v1_checkouts_success_url,
          cancel_url: api_v1_checkouts_cancel_url
        )

        render json: { url: session.url }, status: :ok
      end
    end
  end
end
