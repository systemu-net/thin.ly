# One row per AI call made on a customer's behalf (plan copy, debrief).
# It is both the monthly quota counter for each plan tier and the record of
# what the AI layer costs to run, per customer.
class CreateCopilotRuns < ActiveRecord::Migration[7.2]
  def change
    create_table :copilot_runs do |t|
      t.references :user, null: false, foreign_key: true
      t.references :link_campaign, foreign_key: { on_delete: :nullify }
      t.string  :kind, null: false
      t.string  :model
      t.integer :input_tokens, null: false, default: 0
      t.integer :output_tokens, null: false, default: 0
      t.datetime :created_at, null: false
    end

    add_index :copilot_runs, %i[user_id created_at]
  end
end
