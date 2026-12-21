# thin.ly and LevelCode Cloud bill through separate Stripe accounts after the
# split (StripeAccounts, DEPLOY_CHECKLIST.md §J). LevelCode keeps today's
# account, so each person's customer there is kept as their LevelCode customer;
# `stripe_id` stays thin.ly's. `signup_product` records which product someone
# signed up through: a LevelCode signup gets no thin.ly Stripe customer, and the
# signup notice names the right product.
class AddStripeSplitToUsers < ActiveRecord::Migration[7.2]
  def change
    add_column :users, :levelcode_stripe_id, :string
    add_column :users, :signup_product, :string, null: false, default: "thinly"
    add_index :users, :levelcode_stripe_id
  end
end
