# thin.ly Support: what a creator offers on their @handle page.
#
# Support is sold in units the creator names ("coffee", "pizza", "film roll")
# at a price they set, with an optional funding goal. One row per profile;
# everything is defaulted so switching Support on is a single decision.
class CreateSupportPages < ActiveRecord::Migration[7.2]
  def change
    create_table :support_pages do |t|
      t.references :profile, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.boolean :enabled, null: false, default: false
      t.string  :unit_name, null: false, default: "coffee"
      t.string  :unit_emoji, null: false, default: "☕"
      t.integer :unit_price_cents, null: false, default: 500
      t.string  :currency, null: false, default: "USD"
      t.jsonb   :suggested_quantities, null: false, default: [ 1, 3, 5 ]
      t.boolean :allow_custom_amount, null: false, default: true
      t.string  :headline
      t.text    :thank_you_message
      t.string  :goal_title
      t.bigint  :goal_amount_cents
      # The goal counts support paid since this moment, so a new goal starts
      # from zero without touching history.
      t.datetime :goal_started_at
      t.boolean :show_supporters, null: false, default: true
      t.timestamps
    end
  end
end
