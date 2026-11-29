# A channel is one place a campaign's budget goes: "Reddit Ads, $180", or a free
# placement such as "Email to your list". Each channel owns its tracked links,
# its launch kit (copy + checklist) and its share of the money, which is what
# lets the report say where every dollar went and what it brought back.
class CreateCampaignChannels < ActiveRecord::Migration[7.2]
  disable_ddl_transaction!

  def up
    create_table :campaign_channels do |t|
      t.references :link_campaign, null: false, foreign_key: { on_delete: :cascade }
      t.string  :key, null: false
      t.string  :name, null: false
      t.string  :kind, null: false, default: "paid"
      t.string  :status, null: false, default: "planned"
      t.bigint  :budget_cents, null: false, default: 0
      t.integer :position, null: false, default: 0
      t.string  :utm_source
      t.string  :utm_medium
      t.jsonb   :creative, null: false, default: {}
      t.jsonb   :checklist, null: false, default: []
      t.jsonb   :targeting, null: false, default: []
      t.jsonb   :benchmark, null: false, default: {}
      t.jsonb   :forecast, null: false, default: {}
      t.text    :rationale
      t.string  :launch_url
      t.datetime :launched_at
      t.timestamps
    end

    add_index :campaign_channels, %i[link_campaign_id position]
    add_index :campaign_channels, %i[link_campaign_id key], unique: true

    # links is a hot table: add the column without a default (metadata-only) and
    # build the index without blocking writes.
    add_column :links, :campaign_channel_id, :bigint
    add_column :links, :variant, :string
    add_index :links, :campaign_channel_id, algorithm: :concurrently
    add_foreign_key :links, :campaign_channels, on_delete: :nullify, validate: false
    validate_foreign_key :links, :campaign_channels
  end

  def down
    remove_foreign_key :links, :campaign_channels
    remove_index :links, :campaign_channel_id
    remove_column :links, :variant
    remove_column :links, :campaign_channel_id
    drop_table :campaign_channels
  end
end
