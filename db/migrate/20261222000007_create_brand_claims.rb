class CreateBrandClaims < ActiveRecord::Migration[8.1]
  def change
    create_table :brand_claims do |t|
      t.references :profile, null: false, foreign_key: { on_delete: :cascade }
      t.string :handle, null: false
      t.string :domain, null: false
      t.string :status, null: false, default: "pending_dns"
      t.string :dns_token
      t.datetime :verified_at
      t.datetime :expires_at, null: false
      t.timestamps
      t.index :profile_id, unique: true,
        where: "status IN ('pending_dns','pending_review','approved')", name: "one_active_claim_per_profile"
      t.index :handle, unique: true, where: "status = 'approved'", name: "one_approved_claim_per_brand"
      t.index [ :status, :expires_at ]
      t.check_constraint "status IN ('pending_dns','pending_review','approved','rejected','cancelled','expired','revoked')",
        name: "valid_brand_claim_status"
    end

    create_table :brand_claim_events do |t|
      t.references :brand_claim, null: false, foreign_key: { on_delete: :cascade }
      t.references :actor, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :status, null: false
      t.text :note
      t.datetime :created_at, null: false
    end
  end
end
