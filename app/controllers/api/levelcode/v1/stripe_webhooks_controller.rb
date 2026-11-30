module Api
  module Levelcode
    module V1
      # POST /api/levelcode/v1/stripe_webhooks — events from LevelCode's own Stripe
      # account. thin.ly's account posts to /api/v1/webhooks.
      #
      # Used only after the split (StripeAccounts.split?). Before it, the two
      # products share one account and one endpoint, and an event claimed here
      # would never reach thin.ly's handlers, so it is answered and left alone.
      class StripeWebhooksController < ::ApplicationController
        skip_before_action :verify_authenticity_token

        def create
          unless StripeAccounts.split?
            Rails.logger.warn("[LevelCode Stripe] Event received before the split; /api/v1/webhooks handles it")
            return head :ok
          end

          event = Stripe::Webhook.construct_event(
            request.body.read, request.env["HTTP_STRIPE_SIGNATURE"], StripeAccounts.levelcode_webhook_secret
          )
          Rails.logger.info("[LevelCode Stripe] Received: #{event.type} (#{event.id})")
          head(::Levelcode::StripeEvents.process(event) == :retry ? :internal_server_error : :ok)
        rescue JSON::ParserError, Stripe::SignatureVerificationError => e
          Rails.logger.error("[LevelCode Stripe] Rejected: #{e.class}: #{e.message}")
          render json: { error: "Invalid payload or signature" }, status: :bad_request
        end
      end
    end
  end
end
