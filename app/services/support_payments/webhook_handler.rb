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
        shop_order&.settle!(@object)
        support_for_session&.mark_paid!(@object)
      when "checkout.session.expired", "checkout.session.async_payment_failed"
        ShopOrder.where(id: shop_order.id, status: "pending").update_all(status: "failed", updated_at: Time.current) if shop_order
        support_for_session&.mark_failed!
      when "charge.refunded"
        refund_shop_order
        refund_support
      when "account.updated"
        return unless @object.id.present? && @object.id == StripeFields.value(@event, :account)

        CreatorAccount.find_by(stripe_account_id: @object.id)&.sync_from!(@object)
      end
    end

    private

    def shop_order
      return unless StripeFields.value(@object, :metadata, :kind) == "shop" && @object.id.present?

      @shop_order ||= ShopOrder.find_by(stripe_checkout_session_id: @object.id, stripe_account_id: StripeFields.value(@event, :account))
    end

    def refund_shop_order
      intent = StripeFields.value(@object, :payment_intent)
      return if intent.blank?

      scope = ShopOrder.where(stripe_account_id: StripeFields.value(@event, :account))
      order = scope.find_by(stripe_payment_intent_id: intent)
      # A full refund can arrive before checkout completion. Verify the
      # intent against the stored session before trusting a metadata hint.
      if !order && StripeFields.value(@object, :metadata, :kind) == "shop"
        candidate = scope.find_by(id: StripeFields.value(@object, :metadata, :order_id))
        if candidate&.stripe_payment_intent_id == intent
          # Confirmation can have committed between the two lookups.
          order = candidate
        elsif candidate&.status == "pending" && candidate.stripe_checkout_session_id.present?
          # Leave the event unclaimed until we can verify the payment.
          raise Unavailable, "Cannot verify a pending refund" if SupportPayments.reconciliation_blocker

          session = Stripe::Checkout::Session.retrieve(candidate.stripe_checkout_session_id, { stripe_account: candidate.stripe_account_id })
          return unless session.payment_intent == intent

          candidate.settle!(session)
          raise SupportPayments::Unavailable, "Payment is still pending" if candidate.status == "pending"

          order = candidate
        end
      end
      order&.refund!(@object.amount_refunded)
    end

    # Only thin.ly Support sessions, only the row whose stored session id is
    # this one, and only when the event came from that creator's own account.
    def support_for_session
      metadata = @object.metadata
      return nil unless metadata && metadata[:kind] == "support"

      support = Support.find_by(id: metadata[:support_id], stripe_checkout_session_id: @object.id)
      support if support && from_creators_account?(support)
    end

    def refund_support
      intent = StripeFields.value(@object, :payment_intent)
      return if intent.blank?

      support = Support.find_by(stripe_payment_intent_id: intent)
      if support
        support.apply_refund!(@object) if from_creators_account?(support)
        return
      end

      # Refunds can beat checkout.session.completed. Charge metadata is only
      # a lookup hint; verify the intent on our own stored Checkout Session.
      return unless StripeFields.value(@object, :metadata, :kind) == "support"

      candidate = Support.find_by(id: StripeFields.value(@object, :metadata, :support_id))
      return unless candidate && from_creators_account?(candidate)
      return candidate.apply_refund!(@object) if candidate.stripe_payment_intent_id == intent
      return if candidate.stripe_payment_intent_id.present? || candidate.stripe_checkout_session_id.blank?
      raise Unavailable, "Cannot verify a pending refund" if SupportPayments.reconciliation_blocker

      session = Stripe::Checkout::Session.retrieve(candidate.stripe_checkout_session_id, { stripe_account: @event.account })
      return unless session.payment_intent == intent

      candidate.mark_paid!(session, refund: @object)
      raise Unavailable, "Payment is still pending" unless candidate.paid? || candidate.refunded?
    end

    def from_creators_account?(support)
      account_id = @event.respond_to?(:account) ? @event.account : nil
      account_id.present? && account_id == support.user.creator_account&.stripe_account_id
    end
  end
end
