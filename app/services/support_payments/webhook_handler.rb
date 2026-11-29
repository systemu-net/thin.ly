module SupportPayments
  # What Stripe tells us about a creator's connected account after the fact.
  #
  # These events arrive on the Connect webhook (ConnectWebhooksController),
  # already signature-checked and de-duplicated. Each handler finds the row by
  # identifiers WE stored when we created the checkout — never by anything a
  # connected account could have chosen for itself.
  class WebhookHandler
    def self.call(event) = new(event).call

    def initialize(event)
      @event = event
      @object = event.data.object
    end

    def call
      # Memberships (phase 3) ride the same Connect webhook; each handler only
      # touches rows of its own kind.
      Memberships::EventHandler.call(@event) if Memberships::EventHandler.handles?(@event)

      case @event.type
      when "checkout.session.completed", "checkout.session.async_payment_succeeded"
        support_for_session&.mark_paid!(@object)
      when "checkout.session.expired", "checkout.session.async_payment_failed"
        support_for_session&.mark_failed!
      when "charge.refunded"
        support_for_charge&.apply_refund!(@object)
      when "account.updated"
        CreatorAccount.find_by(stripe_account_id: @object.id)&.sync_from!(@object)
      end
    end

    private

    # Only thin.ly Support sessions, only the row whose stored session id is
    # this one, and only when the event came from that creator's own account.
    def support_for_session
      metadata = @object.metadata
      return nil unless metadata && metadata[:kind] == "support"

      support = Support.find_by(id: metadata[:support_id], stripe_checkout_session_id: @object.id)
      support if support && from_creators_account?(support)
    end

    def support_for_charge
      intent = @object.payment_intent
      return nil if intent.blank?

      support = Support.find_by(stripe_payment_intent_id: intent)
      support if support && from_creators_account?(support)
    end

    def from_creators_account?(support)
      account_id = @event.respond_to?(:account) ? @event.account : nil
      account_id.present? && account_id == support.user.creator_account&.stripe_account_id
    end
  end
end
