# The money ledger. One row per "I spent $X on this channel on this day".
# thin.ly never moves money — these are the customer's own figures (typed in,
# imported, or posted through the API) so cost per visitor and cost per
# conversion are computed from what was really paid, not from the plan.
class CreateCampaignSpends < ActiveRecord::Migration[7.2]
  def change
    create_table :campaign_spends do |t|
      t.references :link_campaign, null: false, foreign_key: { on_delete: :cascade }
      t.references :campaign_channel, null: false, foreign_key: { on_delete: :cascade }
      t.bigint :amount_cents, null: false
      t.date   :spent_on, null: false
      t.string :note
      t.string :source, null: false, default: "manual"
      t.timestamps
    end

    add_index :campaign_spends, %i[link_campaign_id spent_on]
  end
end
