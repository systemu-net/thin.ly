# Clover invoices don't include the application fee. Once the invoice has
# settled, read the charge on the same merchant, including any early refund.
class MembershipChargeSyncJob < ApplicationJob
  self.enqueue_after_transaction_commit = true
  queue_as :default

  def perform(payment_id, account_id)
    payment = MembershipPayment.find_by(id: payment_id)
    membership = payment&.membership
    return unless account_id.present? && membership&.profile&.user&.creator_account&.stripe_account_id == account_id
    raise Memberships::Unavailable, "Cannot reconcile creator payments" if SupportPayments.reconciliation_blocker

    options = { stripe_account: account_id }
    intent_id = invoice_intent(payment.stripe_invoice_id, options)
    return unless intent_id

    intent = Stripe::PaymentIntent.retrieve({ id: intent_id, expand: [ "latest_charge" ] }, options)
    charge = intent[:latest_charge]
    return unless StripeFields.value(charge, :payment_intent) == intent_id
    return unless charge[:currency].to_s.upcase == payment.currency && charge[:amount] == payment.amount_cents

    membership.with_lock do
      payment.reload
      return unless payment.membership_id == membership.id

      payment.update!(stripe_payment_intent_id: intent_id, fee_cents: charge[:application_fee_amount].to_i,
                      refunded_cents: [ payment.refunded_cents, charge[:amount_refunded].to_i ].max)
      membership.recount! if payment.saved_change_to_refunded_cents?
    end
  end

  private

  def invoice_intent(invoice_id, options)
    invoice = Stripe::Invoice.retrieve({ id: invoice_id, expand: [ "payments" ] }, options)
    return unless invoice.id == invoice_id && !StripeFields.value(invoice, :payments, :has_more)

    # The membership ledger represents one card payment per invoice.
    paid = Array(StripeFields.value(invoice, :payments, :data)).select { |row| row[:status] == "paid" }
    StripeFields.value(paid.first, :payment, :payment_intent) if paid.one?
  end
end
