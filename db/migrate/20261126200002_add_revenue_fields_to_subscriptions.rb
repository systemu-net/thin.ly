# What a subscription is worth per month, kept on the row so the cockpit can sum
# revenue without asking Stripe, and the moments it started and stopped paying.
#
# `mrr_cents` is the monthly equivalent of the list price (a $90/year plan is
# 750). It was impossible to recover before: cancelling cleared the price id and
# reset the plan to Free, so nothing said what the customer used to pay.
class AddRevenueFieldsToSubscriptions < ActiveRecord::Migration[7.2]
  def change
    add_column :subscriptions, :mrr_cents, :integer, null: false, default: 0
    add_column :subscriptions, :paying_since, :datetime
    add_column :subscriptions, :canceled_at, :datetime
    add_index :subscriptions, %i[product status]
  end
end
