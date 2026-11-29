# Moves an existing thin.ly subscription to another Stripe price — an upgrade,
# a downgrade, or the cheaper plan offered to someone about to cancel.
#
# Both directions switch right away and let Stripe prorate: an upgrade charges
# the difference now, a downgrade credits the unused part of the old price to
# the next invoice. (Downgrades used to swap the price with no credit at all
# while the page promised "end of billing period" — the customer lost the
# higher plan at once and paid for it anyway.)
module PlanSwitch
  module_function

  # => :upgraded, :downgraded or :same
  def call(stripe_subscription_id, new_price)
    stripe_subscription = Stripe::Subscription.retrieve(stripe_subscription_id)
    item = stripe_subscription.items.data[0]
    return :same if item.price.id == new_price.id

    current_amount = item.price.unit_amount
    new_amount = new_price.unit_amount
    Stripe::Subscription.update(
      stripe_subscription_id,
      items: [ { id: item.id, price: new_price.id } ],
      proration_behavior: "create_prorations",
      payment_behavior: "allow_incomplete"
    )
    # Without both amounts there is no honest comparison; call it a downgrade so
    # nobody is told they were charged more.
    current_amount && new_amount && new_amount > current_amount ? :upgraded : :downgraded
  end

  def price_for(lookup_key)
    Stripe::Price.list(lookup_keys: [ lookup_key ], expand: [ "data.product" ]).data[0]
  end
end
