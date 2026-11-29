# Failed-payment recovery: when a card started failing, and what the customer
# has been told so far (`dunning`: the open invoice and its hosted payment page,
# the amount, Stripe's next retry, how many notices went out). Cleared again
# the moment a payment goes through.
class AddPaymentRecoveryToSubscriptions < ActiveRecord::Migration[7.2]
  def change
    add_column :subscriptions, :past_due_since, :datetime
    add_column :subscriptions, :dunning, :jsonb, null: false, default: {}
    add_index :subscriptions, :past_due_since
  end
end
