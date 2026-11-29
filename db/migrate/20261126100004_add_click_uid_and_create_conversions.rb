# Closing the loop from "someone clicked" to "someone signed up / bought".
#
# clicks.uid is a random public id handed to the destination as ?tly_cid=…;
# the destination reports it back (browser snippet or server postback) and the
# resulting conversion row is tied to the exact link, channel and campaign that
# earned it.
class AddClickUidAndCreateConversions < ActiveRecord::Migration[7.2]
  disable_ddl_transaction!

  def up
    # clicks is the largest table in the system: nullable column (metadata-only)
    # plus a concurrent partial index so neither step blocks redirects.
    add_column :clicks, :uid, :string
    add_index :clicks, :uid, unique: true, where: "uid IS NOT NULL", algorithm: :concurrently

    create_table :conversions do |t|
      t.references :link, null: false, foreign_key: { on_delete: :cascade }
      t.references :link_campaign, foreign_key: { on_delete: :nullify }
      t.references :campaign_channel, foreign_key: { on_delete: :nullify }
      t.references :click, foreign_key: { on_delete: :nullify }
      t.string  :event_name, null: false, default: "conversion"
      t.bigint  :value_cents, null: false, default: 0
      t.string  :currency, null: false, default: "USD"
      t.string  :external_id
      t.string  :source, null: false, default: "pixel"
      t.jsonb   :metadata, null: false, default: {}
      t.datetime :occurred_at, null: false
      t.timestamps
    end

    add_index :conversions, %i[link_campaign_id occurred_at]
    # The same order/signup reported twice (page reload, retried postback) must
    # count once.
    add_index :conversions, %i[link_id event_name external_id],
              unique: true, where: "external_id IS NOT NULL",
              name: "index_conversions_on_link_event_external_id"
  end

  def down
    drop_table :conversions
    remove_index :clicks, :uid
    remove_column :clicks, :uid
  end
end
