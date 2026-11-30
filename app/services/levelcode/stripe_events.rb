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
    module_function

    # :ok when handled or skipped; :retry when the wallet sync failed and Stripe
    # should deliver the event again (same reasoning as thin.ly's endpoint).
    def process(event)
      # LevelCode has no connected accounts; nothing from one is its business.
      return :ok if event.respond_to?(:account) && event.account.present?

      begin
        ProcessedStripeEvent.mark_as_processed!(event.id, event.type)
      rescue ActiveRecord::RecordNotUnique
        Rails.logger.info("[LevelCode Stripe] Skipping duplicate: #{event.id}")
        return :ok
      end

      begin
        WebhookSync.call(event)
        :ok
      rescue StandardError => e
        # Money-critical: release the claim so Stripe's retry runs the sync again.
        ProcessedStripeEvent.where(stripe_event_id: event.id).delete_all
        Rails.logger.error("[LevelCode Stripe] Wallet sync failed; released for retry: #{event.id} (#{e.class}: #{e.message})")
        :retry
      end
    end
  end
end
