module Api
  module V1
    class BillingsController < ApplicationController
      include ThinlyBillingFreeze

      before_action :authenticate_user!
      before_action :refuse_while_billing_frozen, only: %i[create]
      skip_before_action :verify_authenticity_token

      # Portal screens a link may open straight onto. "payment_method_update"
      # lands on the card form, which is the whole job when a payment failed.
      FLOWS = %w[payment_method_update].freeze

      # GET /api/v1/billing — the plan, what it costs, and whether a payment is failing.
      def show
        render json: BillingStatus.for(current_user), status: :ok
      end

      # POST /api/v1/billings { flow: "payment_method_update" } — a Stripe billing portal session.
      def create
        options = { customer: StripeAccounts.ensure_thinly_customer!(current_user), return_url: return_url }
        options[:flow_data] = { type: params[:flow] } if FLOWS.include?(params[:flow])
        # A portal configuration with cancelling switched off sends cancellations
        # through thin.ly's own flow (reasons and offers) instead of Stripe's.
        options[:configuration] = ENV["STRIPE_PORTAL_CONFIGURATION"] if ENV["STRIPE_PORTAL_CONFIGURATION"].present?

        begin
          session = Stripe::BillingPortal::Session.create(options)
        rescue Stripe::StripeError => e
          message = (e.error.message if e.respond_to?(:error) && e.error) || e.message
          return render json: { error: { message: message } }.to_json, status: 400
        end

        render json: { url: session.url }.to_json, status: 200
      end

      private

      # Back to the billing page, which says what happened next.
      def return_url
        suffix = params[:flow] == "payment_method_update" ? "?updated=card" : ""
        "#{SalesMessages.app_origin}/settings/billing#{suffix}"
      end
    end
  end
end
