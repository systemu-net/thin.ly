module Memberships
  # Stripe events about memberships on creators' connected accounts
  # (CREATOR_PAGES.md §10, phase 3), from the Connect webhook — already
  # signature-checked and de-duplicated there. Every handler also works if the
  # same event arrives twice, or out of order.
  #
  # A membership is found only by ids thin.ly stored (checkout session,
  # subscription, invoice, payment intent) or the membership id thin.ly put in
  # the metadata, and only when the event came from that creator's own
  # account.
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
        membership_for_subscription(@object)&.apply_subscription!(@object)
      when "invoice.paid", "invoice.payment_succeeded"
        invoice_paid
      when "invoice.payment_failed"
        membership_for_subscription_id(StripeFields.invoice_subscription(@object))&.then do |m|
          m.update!(status: "past_due") if m.status == "active"
        end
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
      membership = membership_for_subscription_id(StripeFields.invoice_subscription(@object))
      return unless membership

      membership.record_payment!(@object)
      membership.activate!
      membership.update!(status: "active") if membership.status == "past_due"
      intent = StripeFields.invoice_payment_intent(@object)
      MembershipPayment.where(stripe_invoice_id: @object.id, stripe_payment_intent_id: nil).update_all(stripe_payment_intent_id: intent) if intent
    end

    # Newer API versions name an invoice's payment intent only on its
    # InvoicePayment; refunds arrive by payment intent, so keep it.
    def remember_payment_intent
      invoice_id = StripeFields.value(@object, :invoice)
      intent = StripeFields.value(@object, :payment, :payment_intent)
      return if invoice_id.blank? || intent.blank?

      now = Time.current
      MembershipPayment.upsert_all(
        [ { stripe_invoice_id: invoice_id, stripe_payment_intent_id: intent, created_at: now, updated_at: now } ],
        unique_by: :stripe_invoice_id,
        on_duplicate: Arel.sql("stripe_payment_intent_id = EXCLUDED.stripe_payment_intent_id, updated_at = EXCLUDED.updated_at")
      )
    end

    def charge_refunded
      intent = StripeFields.value(@object, :payment_intent)
      return if intent.blank?

      payment = MembershipPayment.includes(:membership).find_by(stripe_payment_intent_id: intent)
      return unless payment&.membership && from_creators_account?(payment.membership)

      payment.update!(refunded_cents: StripeFields.value(@object, :amount_refunded).to_i)
      payment.membership.recount!
    end

    def membership_for_session
      metadata = StripeFields.metadata(@object)
      return nil unless StripeFields.value(metadata, :kind) == "membership"

      membership = Membership.find_by(id: StripeFields.value(metadata, :membership_id), stripe_checkout_session_id: @object.id)
      membership if membership && from_creators_account?(membership)
    end

    def membership_for_subscription(subscription)
      membership = Membership.find_by(stripe_subscription_id: subscription.id)
      if membership.nil?
        metadata = StripeFields.metadata(subscription)
        return nil unless StripeFields.value(metadata, :kind) == "membership"

        membership = Membership.find_by(id: StripeFields.value(metadata, :membership_id), stripe_subscription_id: [ nil, subscription.id ])
      end
      membership if membership && from_creators_account?(membership)
    end

    def membership_for_subscription_id(subscription_id)
      return nil if subscription_id.blank?

      membership = Membership.find_by(stripe_subscription_id: subscription_id)
      membership if membership && from_creators_account?(membership)
    end

    def from_creators_account?(membership)
      @account.present? && @account == membership.profile.user.creator_account&.stripe_account_id
    end
  end
end
