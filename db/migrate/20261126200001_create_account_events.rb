# The revenue and retention ledger behind the sales cockpit.
#
# One row per thing that changed what a customer pays (new, expansion,
# contraction, churn, reactivation) or per retention moment worth counting.
# Revenue history must outlive the person: deleting a user nullifies the link
# instead of erasing the row, so last month's churn does not silently shrink.
class CreateAccountEvents < ActiveRecord::Migration[7.2]
  def change
    create_table :account_events do |t|
      t.references :user, null: true, foreign_key: { on_delete: :nullify }
      t.string :name, null: false
      t.integer :mrr_delta_cents, null: false, default: 0
      t.integer :mrr_after_cents, null: false, default: 0
      t.jsonb :properties, null: false, default: {}
      t.datetime :occurred_at, null: false
      t.timestamps
    end

    add_index :account_events, %i[name occurred_at]
    add_index :account_events, %i[user_id occurred_at]
  end
end
