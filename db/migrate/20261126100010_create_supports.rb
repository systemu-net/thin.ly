# thin.ly Support: one payment from a supporter to a creator.
#
# The row is written `pending` before the supporter is sent to Stripe and only
# becomes `paid` on what Stripe itself reports (Support#mark_paid!). It carries
# its own attribution — the click, link, channel and campaign that brought the
# supporter — because that is the thing no other creator platform can tell a
# creator: which post, link or channel actually earned the money.
#
# page / profile / user are all stored on purpose: the page for its settings,
# the profile for the public wall, the user for the creator's own queries.
class CreateSupports < ActiveRecord::Migration[7.2]
  def change
    create_table :supports do |t|
      t.references :support_page, null: false, foreign_key: { on_delete: :cascade }
      t.references :profile, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: true, index: false
      t.bigint  :amount_cents, null: false
      t.string  :currency, null: false, default: "USD"
      t.integer :quantity, null: false, default: 1
      # thin.ly's application fee, fixed when the checkout is created so a later
      # plan change never rewrites what a past payment was charged.
      t.bigint  :platform_fee_cents, null: false, default: 0
      t.string  :supporter_name
      t.string  :supporter_email
      t.text    :message
      t.boolean :is_private, null: false, default: false
      t.string  :status, null: false, default: "pending"
      t.string  :stripe_checkout_session_id
      t.string  :stripe_payment_intent_id
      # Attribution. Each survives the thing it points at being deleted.
      t.references :click, foreign_key: { on_delete: :nullify }
      t.references :link, foreign_key: { on_delete: :nullify }
      t.references :link_campaign, foreign_key: { on_delete: :nullify }
      t.references :campaign_channel, foreign_key: { on_delete: :nullify }
      t.jsonb   :utm, null: false, default: {}
      t.string  :referrer
      t.text    :reply
      t.datetime :replied_at
      t.boolean :hidden, null: false, default: false
      t.datetime :paid_at
      t.timestamps
    end

    add_index :supports, %i[user_id status paid_at]
    add_index :supports, :stripe_checkout_session_id, unique: true, where: "stripe_checkout_session_id IS NOT NULL"
    add_index :supports, :stripe_payment_intent_id
  end
end
