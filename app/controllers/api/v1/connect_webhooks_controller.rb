module Api
  module V1
    # Stripe → thin.ly, for events on creators' CONNECTED accounts (thin.ly
    # Support). Kept apart from WebhooksController on purpose: that one handles
    # thin.ly's own subscriptions, and nothing here may ever touch that path.
    #
    #   POST /api/v1/webhooks/connect
    #
    # Configure a Connect endpoint in Stripe ("Listen to events on Connected
    # accounts") and put its signing secret in
    # STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET. See SUPPORT_SETUP.md.
    class ConnectWebhooksController < ApplicationController
      skip_before_action :verify_authenticity_token

      def create
        secret = SupportPayments.connect_webhook_secret
        return render json: { error: "The Connect webhook is not configured." }, status: :service_unavailable if secret.blank?

        begin
          # raw_post is the body exactly as sent, whatever has read the stream
          # before us — the signature is over those bytes and nothing else.
          event = Stripe::Webhook.construct_event(request.raw_post, request.env["HTTP_STRIPE_SIGNATURE"], secret)
        rescue JSON::ParserError
          return render json: { error: "Invalid payload" }, status: :bad_request
        rescue Stripe::SignatureVerificationError
          return render json: { error: "Invalid signature" }, status: :bad_request
        end

        # Claim the event first so only one delivery of it is ever handled.
        begin
          ProcessedStripeEvent.mark_as_processed!(event.id, event.type)
        rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
          return head :ok
        end

        begin
          SupportPayments::WebhookHandler.call(event)
        rescue StandardError => e
          # Release the claim and ask Stripe to deliver it again: a payment
          # must not be left unrecorded because of a passing failure here.
          ProcessedStripeEvent.where(stripe_event_id: event.id).delete_all
          Rails.logger.error("[Stripe Connect Webhook] #{event.type} (#{event.id}) failed: #{e.class}: #{e.message}")
          return head :internal_server_error
        end

        head :ok
      end
    end
  end
end
