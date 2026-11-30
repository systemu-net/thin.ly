# frozen_string_literal: true

module Levelcode
  # Stripe events from LevelCode's own account, once thin.ly bills through an
  # account of its own (StripeAccounts). They reach the app two ways: LevelCode's
  # endpoint, /api/levelcode/v1/stripe_webhooks, and thin.ly's old endpoint,
  # which LevelCode's account keeps posting to until its URL is changed.
  #
  # Before the split, thin.ly's endpoint runs WebhookSync for every event
  # itself, so this is used only after it.
  module StripeEvents
    # Only the claim's own conflict means "already handled". The same errors
    # raised by the wallet sync are failures, and Stripe should retry them.
    AlreadyHandled = Class.new(StandardError)

    module_function

    # :ok when handled or skipped; :retry when the wallet sync failed and Stripe
    # should deliver the event again (same reasoning as thin.ly's endpoint).
    #
    # The claim and the wallet sync commit together, as in
    # Api::V1::ConnectWebhooksController#handle_once: if the sync fails, or the
    # process dies part way, the claim rolls back with it, so Stripe's retry
    # runs the sync instead of being skipped as a duplicate.
    def process(event)
      # LevelCode has no connected accounts; nothing from one is its business.
      return :ok if event.respond_to?(:account) && event.account.present?

      ActiveRecord::Base.transaction do
        claim!(event)
        WebhookSync.call(event)
      end
      :ok
    rescue AlreadyHandled
      Rails.logger.info("[LevelCode Stripe] Skipping duplicate: #{event.id}")
      :ok
    rescue StandardError => e
      Rails.logger.error("[LevelCode Stripe] Wallet sync failed; Stripe will retry: #{event.id} (#{e.class}: #{e.message})")
      :retry
    end

    def claim!(event)
      ProcessedStripeEvent.mark_as_processed!(event.id, event.type)
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      raise AlreadyHandled
    end
  end
end
