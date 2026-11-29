# Memberships (CREATOR_PAGES.md §8 and §10, phase 3): tiers a creator offers,
# the members who join them, and each paid invoice. Subscriptions live on the
# creator's own connected Stripe account; thin.ly keeps only its application
# fee.
class CreateMemberships < ActiveRecord::Migration[7.2]
  def change
    create_table :membership_tiers do |t|
      t.references :profile, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :name, null: false
      t.integer :price_cents, null: false
      t.string :currency, null: false, default: "USD"
      t.string :interval, null: false, default: "month"
      t.jsonb :benefits, null: false, default: []
      t.text :welcome_note
      t.integer :position, null: false, default: 0
      t.boolean :active, null: false, default: true
      # Made on the creator's account the first time someone joins.
      t.string :stripe_product_id
      t.string :stripe_price_id
      # Which price, amount and interval the stored Stripe price was made for.
      t.string :stripe_price_key
      t.timestamps
    end
    add_index :membership_tiers, %i[profile_id position]

    create_table :memberships do |t|
      t.references :profile, null: false, foreign_key: { on_delete: :cascade }
      t.references :member_user, null: false, foreign_key: { to_table: :users, on_delete: :cascade }, index: false
      t.references :tier, foreign_key: { to_table: :membership_tiers, on_delete: :nullify }
      # "tier", or "monthly" for Make this monthly (recurring support, no tier).
      t.string :kind, null: false, default: "tier"
      t.string :status, null: false, default: "incomplete"
      t.integer :amount_cents, null: false
      t.string :currency, null: false
      t.string :interval, null: false
      t.integer :platform_fee_bps, null: false, default: 0
      t.string :stripe_checkout_session_id
      t.string :stripe_subscription_id
      t.string :stripe_customer_id
      t.datetime :current_period_end
      t.boolean :cancel_at_period_end, null: false, default: false
      t.datetime :started_at
      t.datetime :ended_at
      t.integer :total_paid_cents, null: false, default: 0
      t.boolean :notify_posts, null: false, default: true
      t.datetime :creator_notified_at
      # Where the member came from, as for supports.
      t.bigint :click_id
      t.bigint :link_id
      t.bigint :link_campaign_id
      t.bigint :campaign_channel_id
      t.references :post, foreign_key: { on_delete: :nullify }
      t.jsonb :utm, null: false, default: {}
      t.string :referrer
      t.timestamps
    end
    add_index :memberships, %i[profile_id status]
    add_index :memberships, %i[member_user_id status]
    add_index :memberships, :stripe_checkout_session_id, unique: true, where: "stripe_checkout_session_id IS NOT NULL"
    add_index :memberships, :stripe_subscription_id, unique: true, where: "stripe_subscription_id IS NOT NULL"

    # One row per paid invoice, so a replayed event changes nothing.
    create_table :membership_payments do |t|
      t.references :membership, foreign_key: { on_delete: :cascade }
      t.string :stripe_invoice_id, null: false
      t.string :stripe_payment_intent_id
      t.integer :amount_cents, null: false, default: 0
      t.integer :fee_cents, null: false, default: 0
      t.integer :refunded_cents, null: false, default: 0
      t.string :currency
      t.datetime :paid_at
      t.timestamps
    end
    add_index :membership_payments, :stripe_invoice_id, unique: true
    add_index :membership_payments, :stripe_payment_intent_id

    # Members-only posts: the lowest tier that sees it (nil: any member).
    add_reference :posts, :min_tier, foreign_key: { to_table: :membership_tiers, on_delete: :nullify }
    add_column :posts, :members_notified_at, :datetime

    add_column :support_pages, :stripe_monthly_product_id, :string
    add_column :creator_accounts, :stripe_portal_configuration_id, :string
  end
end
