class CreateShop < ActiveRecord::Migration[7.2]
  def change
    create_table :shop_listings do |t|
      t.references :profile, null: false, foreign_key: true
      t.string :kind, null: false
      t.string :title, null: false
      t.text :description, null: false
      t.string :cover_key
      t.integer :amount_cents, null: false
      t.string :currency, null: false
      t.integer :delivery_days
      t.string :file_key
      t.string :filename
      t.boolean :published, null: false, default: false
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end

    create_table :shop_orders do |t|
      t.references :shop_listing, null: false, foreign_key: true
      t.references :buyer, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :kind, null: false
      t.string :title, null: false
      t.text :description, null: false
      t.integer :amount_cents, null: false
      t.string :currency, null: false
      t.integer :platform_fee_cents, null: false
      t.integer :refunded_cents, null: false, default: 0
      t.integer :delivery_days
      t.string :file_key
      t.string :filename
      t.text :brief
      t.string :status, null: false, default: "pending"
      t.datetime :paid_at
      t.datetime :delivered_at
      t.string :stripe_account_id, null: false
      t.string :stripe_checkout_session_id
      t.string :stripe_payment_intent_id
      t.timestamps
      t.index :stripe_checkout_session_id, unique: true
      t.index :stripe_payment_intent_id, unique: true
      t.index [ :buyer_id, :shop_listing_id ], unique: true, where: "kind = 'download' AND status IN ('pending','delivered')",
              name: "one_active_download_per_buyer"
    end
  end
end
