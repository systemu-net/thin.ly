# thin.ly Support: a creator's own Stripe account, connected to the platform.
#
# Payments for a creator are charged directly on THEIR Stripe account (Connect,
# Standard accounts): they own the balance, the payouts, the refunds and the
# disputes, and thin.ly only ever receives its application fee. This row is the
# link between a user and that account, plus a cached copy of the three flags
# Stripe uses to say whether the account can take money yet.
class CreateCreatorAccounts < ActiveRecord::Migration[7.2]
  def change
    create_table :creator_accounts do |t|
      t.references :user, null: false, foreign_key: true, index: { unique: true }
      t.string  :stripe_account_id, null: false
      t.boolean :charges_enabled, null: false, default: false
      t.boolean :payouts_enabled, null: false, default: false
      t.boolean :details_submitted, null: false, default: false
      t.string  :country
      t.string  :default_currency
      t.timestamps
    end

    add_index :creator_accounts, :stripe_account_id, unique: true
  end
end
