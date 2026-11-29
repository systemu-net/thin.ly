# A campaign used to be a named bag of links. A *guided* campaign also carries
# what the customer is trying to achieve and what they are prepared to spend, so
# thin.ly can plan the work, pace the money and judge the result.
#
# Every column is nullable or defaulted: existing campaigns stay "classic"
# (goal IS NULL) and nothing about them changes.
class AddGuidedCampaignFieldsToLinkCampaigns < ActiveRecord::Migration[7.2]
  def change
    change_table :link_campaigns, bulk: true do |t|
      t.string  :goal
      t.bigint  :budget_cents, default: 0, null: false
      t.string  :currency, default: "USD", null: false
      t.date    :starts_on
      t.date    :ends_on
      t.string  :destination_url
      t.string  :brand_name
      t.text    :offer
      t.string  :audience
      t.text    :audience_notes
      t.jsonb   :plan, default: {}, null: false
      t.integer :kpi_target
      t.boolean :track_conversions, default: true, null: false
      t.datetime :launched_at
    end

    add_index :link_campaigns, %i[user_id goal]
  end
end
