module Memberships
  # Stripe events about memberships on creators' connected accounts
  # (CREATOR_PAGES.md §10, phase 3), from the Connect webhook — already
  # signature-checked and de-duplicated there.
  #
  # A membership is found only by ids thin.ly stored (checkout session,
  # subscription, invoice, payment intent) on the creator's own account.
  # A membership id in metadata is a hint, not proof of payment.
  class EventHandler
    HANDLED = %w[
      checkout.session.completed checkout.session.async_payment_succeeded checkout.session.expired
      customer.subscription.created customer.subscription.updated customer.subscription.deleted
      invoice.paid invoice.payment_succeeded invoice.payment_failed invoice_payment.paid charge.refunded
    ].freeze

    def self.handles?(event) = HANDLED.include?(event.type)

    def self.call(event) = new(event).call

    def initialize(event)
      @event = event
      @object = event.data.object
      @account = event.respond_to?(:account) ? event.account : nil
    end

    def call
      case @event.type
      when "checkout.session.completed", "checkout.session.async_payment_succeeded"
        session_completed
      when "checkout.session.expired"
        membership_for_session&.then { |m| m.update!(status: "canceled") if m.status == "incomplete" }
      when "customer.subscription.created", "customer.subscription.updated", "customer.subscription.deleted"
        membership_for_subscription_id(@object.id, StripeFields.metadata(@object))&.apply_subscription!(@object)
      when "invoice.paid", "invoice.payment_succeeded"
        invoice_paid
      when "invoice.payment_failed"
        invoice_failed
      when "invoice_payment.paid"
        remember_payment_intent
      when "charge.refunded"
        charge_refunded
      end
    end

    private

    def session_completed
      return unless StripeFields.value(@object, :mode) == "subscription"

      membership = membership_for_session
      return unless membership
      return unless %w[paid no_payment_required].include?(StripeFields.value(@object, :payment_status).to_s)

      membership.activate!(subscription_id: StripeFields.value(@object, :subscription), customer_id: StripeFields.value(@object, :customer))
    end

    def invoice_paid
      details = StripeFields.value(@object, :parent, :subscription_details) || StripeFields.value(@object, :subscription_details)
      membership = membership_for_subscription_id(StripeFields.invoice_subscription(@object), StripeFields.metadata(details))
      return unless membership

      membership.with_lock do
        # invoice.paid and invoice.payment_succeeded can describe the same
        # invoice. A replay must not undo a newer failure or a reconciled fee.
        return if membership.payments.exists?(stripe_invoice_id: @object.id)

        membership.record_payment!(@object)
        membership.activate!
        membership.update!(status: "active") if membership.status == "past_due"
        payment = membership.payments.find_by!(stripe_invoice_id: @object.id)
        intent = StripeFields.invoice_payment_intent(@object)
        payment.update!(stripe_payment_intent_id: intent) if intent && !payment.stripe_payment_intent_id
        if payment.amount_cents.positive? && StripeFields.value(@object, :application_fee_amount).nil?
          MembershipChargeSyncJob.perform_later(payment.id, @account)
        end
      end
    end

    def invoice_failed
      membership = membership_for_subscription_id(StripeFields.invoice_subscription(@object))
      return unless membership

      membership.with_lock do
        return unless membership.status == "active"
        return if membership.payments.exists?(stripe_invoice_id: @object.id)

        membership.update!(status: "past_due")
      end
    end

    # Newer API versions name an invoice's payment intent only on its
    # InvoicePayment; refunds arrive by payment intent, so keep it.
    def remember_payment_intent
      invoice_id = StripeFields.value(@object, :invoice)
      intent = StripeFields.value(@object, :payment, :payment_intent)
      return if invoice_id.blank? || intent.blank? || @account.blank?

      existing = MembershipPayment.find_by(stripe_invoice_id: invoice_id)
      return if existing&.stripe_payment_intent_id.present?
      return if existing&.membership && !from_creators_account?(existing.membership)
      return unless CreatorAccount.exists?(stripe_account_id: @account)

      now = Time.current
      MembershipPayment.upsert_all(
        [ { stripe_invoice_id: invoice_id, stripe_payment_intent_id: intent, created_at: now, updated_at: now } ],
        unique_by: :stripe_invoice_id,
        on_duplicate: Arel.sql("stripe_payment_intent_id = EXCLUDED.stripe_payment_intent_id, " \
                               "updated_at = EXCLUDED.updated_at WHERE membership_payments.stripe_payment_intent_id IS NULL")
      )
    end

    def charge_refunded
      intent = StripeFields.value(@object, :payment_intent)
      return if intent.blank?

      payment = MembershipPayment.includes(:membership).find_by(stripe_payment_intent_id: intent)
      return unless payment&.membership && from_creators_account?(payment.membership)

      membership = payment.membership
      membership.with_lock do
        refunded = StripeFields.value(@object, :amount_refunded).to_i
        return unless refunded > payment.reload.refunded_cents

        payment.update!(refunded_cents: refunded)
        membership.recount!
      end
    end

    def membership_for_session
      metadata = StripeFields.metadata(@object)
      return nil unless StripeFields.value(metadata, :kind) == "membership"

      membership = Membership.find_by(id: StripeFields.value(metadata, :membership_id), stripe_checkout_session_id: @object.id)
      membership if membership && from_creators_account?(membership)
    end

    def membership_for_subscription_id(subscription_id, metadata = nil)
      return nil if subscription_id.blank?

      membership = Membership.find_by(stripe_subscription_id: subscription_id)
      return from_creators_account?(membership) ? membership : nil if membership
      return unless StripeFields.value(metadata, :kind) == "membership"

      # The first invoice or subscription can arrive before Checkout. Only
      # our stored session can prove which subscription the member bought.
      candidate = Membership.find_by(id: StripeFields.value(metadata, :membership_id))
      return unless candidate && from_creators_account?(candidate)
      return candidate if candidate.stripe_subscription_id == subscription_id
      return if candidate.stripe_subscription_id.present? || candidate.stripe_checkout_session_id.blank?
      raise Unavailable, "Cannot verify a pending membership" if SupportPayments.reconciliation_blocker

      session = Stripe::Checkout::Session.retrieve(candidate.stripe_checkout_session_id, { stripe_account: @account })
      return unless session.id == candidate.stripe_checkout_session_id && session.mode == "subscription"
      raise Unavailable, "Subscription is still pending" if session.subscription.blank?
      return unless session.subscription == subscription_id

      candidate.with_lock do
        return if candidate.stripe_subscription_id.present? && candidate.stripe_subscription_id != subscription_id

        candidate.update!(stripe_subscription_id: subscription_id, stripe_customer_id: session.customer)
      end
      candidate
    end

    def from_creators_account?(membership)
      @account.present? && @account == membership.profile.user.creator_account&.stripe_account_id
    end
  end
end
