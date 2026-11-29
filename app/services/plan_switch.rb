# Moves an existing thin.ly subscription to another Stripe price — an upgrade,
# a downgrade, or the cheaper plan offered to someone about to cancel.
#
# An upgrade is charged now and takes effect only once paid: Stripe invoices
# the prorated difference at once (`always_invoice`), and with
# `pending_if_incomplete` the new price waits as a pending update until that
# invoice is paid. A card that needs confirming leaves it pending; Stripe's
# `invoice.payment_action_required` webhook emails the customer the invoice
# link, and the caller gets it too (:pending). Nobody gets the bigger plan
# before paying for it.
#
# A downgrade switches right away and credits the unused part of the old price
# to the next invoice. (Downgrades used to swap the price with no credit at all
# while the page promised "end of billing period": the customer lost the higher
# plan at once and paid for it anyway.)
#
# Which one it is depends on what each price costs per month, so moving between
# monthly and yearly billing is judged fairly: $99 a month to $288 a year is a
# downgrade.
module PlanSwitch
  # change: :upgraded, :downgraded, :same or :pending. invoice_url: for
  # :pending, the invoice the customer confirms to finish the upgrade.
  Result = Struct.new(:change, :invoice_url, keyword_init: true)

  module_function

  def call(stripe_subscription_id, new_price)
    stripe_subscription = Stripe::Subscription.retrieve(stripe_subscription_id)
    item = stripe_subscription.items.data[0]
    return Result.new(change: :same) if item.price.id == new_price.id

    if upgrade?(item, new_price)
      upgrade(stripe_subscription_id, item, new_price)
    else
      Stripe::Subscription.update(
        stripe_subscription_id,
        items: [ { id: item.id, price: new_price.id } ],
        proration_behavior: "create_prorations",
        payment_behavior: "allow_incomplete"
      )
      Result.new(change: :downgraded)
    end
  end

  # Without both monthly amounts there is no honest comparison; treat it as a
  # downgrade so nobody is told they were charged more.
  def upgrade?(item, new_price)
    current = RevenueLedger.stripe_item_monthly_cents(item)
    proposed = RevenueLedger.stripe_item_monthly_cents({ price: new_price, quantity: RevenueLedger.read(item, :quantity) })
    current && proposed ? proposed > current : false
  end

  def upgrade(stripe_subscription_id, item, new_price)
    updated = Stripe::Subscription.update(
      stripe_subscription_id,
      items: [ { id: item.id, price: new_price.id } ],
      proration_behavior: "always_invoice",
      payment_behavior: "pending_if_incomplete",
      expand: [ "latest_invoice" ]
    )
    return Result.new(change: :upgraded) if RevenueLedger.read(updated, :pending_update).blank?

    invoice = RevenueLedger.read(updated, :latest_invoice)
    Result.new(change: :pending, invoice_url: RevenueLedger.read(invoice, :hosted_invoice_url))
  end

  def price_for(lookup_key)
    Stripe::Price.list(lookup_keys: [ lookup_key ], expand: [ "data.product" ]).data[0]
  end
end
