module Api
  module V1
    # Changing or ending a thin.ly plan from inside the app (SaveOffers): the
    # numbers to weigh it by, one offer that fits the reason, and a cancel that
    # is always one click away.
    class SubscriptionChangesController < ApplicationController
      include ThinlyBillingFreeze

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :require_browser_session!
      before_action :refuse_while_billing_frozen, except: %i[options]

      rescue_from SaveOffers::Unavailable do |error|
        render json: { error: error.message }, status: :unprocessable_content
      end

      rescue_from Stripe::StripeError do |error|
        Rails.logger.error("[SubscriptionChanges] Stripe error for user #{current_user&.id}: #{error.class}: #{error.message}")
        render json: { error: "Stripe didn't accept that change. Nothing was changed — try again, or write to support@thin.ly." },
               status: :bad_gateway
      end

      # GET /api/v1/subscription/cancel_options
      def options
        render json: SaveOffers.options(current_user), status: :ok
      end

      # POST /api/v1/subscription/save { offer: "pause" | "discount" | "downgrade", months, reason, comment }
      def save
        message = SaveOffers.save!(current_user, offer: params[:offer], months: params[:months],
                                                 reason: params[:reason], comment: params[:comment])
        respond(message)
      end

      # POST /api/v1/subscription/cancel { reason, comment }
      def cancel
        respond(SaveOffers.schedule_cancel!(current_user, reason: params[:reason], comment: params[:comment]))
      end

      # POST /api/v1/subscription/keep — undo a scheduled cancellation
      def keep
        respond(SaveOffers.keep!(current_user))
      end

      # POST /api/v1/subscription/resume — end a pause early
      def resume
        respond(SaveOffers.resume!(current_user))
      end

      # POST /api/v1/subscription/annual — monthly to yearly (two months free)
      def annual
        respond(AnnualSwitch.call(current_user))
      end

      private

      def respond(message)
        render json: { message: message, billing: BillingStatus.for(current_user.reload) }, status: :ok
      end
    end
  end
end
