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

        # Connect can deliver test events to the live URL. Acknowledge them
        # before claiming their IDs or changing a real creator's account.
        return head(:ok) if Rails.env.production? && event[:livemode] != true

        handled = handle_once(event)
        handled == :failed ? head(:internal_server_error) : head(:ok)
      end

      private

      # The claim and everything the handler writes commit together, in one
      # transaction. If the handler fails, or the process dies part way, the
      # claim is never committed, so Stripe's next delivery handles the event
      # again; a claim can't outlive an event that wasn't recorded. Emails and
      # other jobs the handler queues wait for the commit (Active Job enqueues
      # after the transaction commits), so a rolled-back attempt sends nothing.
      #
      # A second delivery arriving meanwhile blocks on the claim's unique index
      # until the first finishes, then sees it as handled (or, if the first
      # rolled back, handles it itself).
      #
      # => :handled, :duplicate or :failed
      def handle_once(event)
        ActiveRecord::Base.transaction do
          claim!(event)
          SupportPayments::WebhookHandler.call(event)
        end
        :handled
      rescue AlreadyHandled
        :duplicate
      rescue StandardError => e
        # Ask Stripe to deliver it again: a payment must not be left unrecorded
        # because of a passing failure here.
        Rails.logger.error("[Stripe Connect Webhook] #{event.type} (#{event.id}) failed: #{e.class}: #{e.message}")
        :failed
      end

      # Only the claim's own conflict means "already handled". The same errors
      # raised by the handler are failures, and Stripe should retry them.
      AlreadyHandled = Class.new(StandardError)

      def claim!(event)
        ProcessedStripeEvent.mark_as_processed!(event.id, event.type)
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
        raise AlreadyHandled
      end
    end
  end
end
