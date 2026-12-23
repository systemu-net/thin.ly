class AllowBrandRenewals < ActiveRecord::Migration[8.1]
  def change
    # A fresh challenge can coexist with one live approval. Never let a
    # renewal overwrite an earlier decision or inherit its DNS proof.
    add_reference :brand_claims, :renewal_of, foreign_key: { to_table: :brand_claims, on_delete: :nullify }
    add_index :brand_claims, :profile_id, unique: true, where: "status = 'approved'", name: "one_approved_brand_per_profile"
    add_index :brand_claims, :profile_id, unique: true,
      where: "status IN ('pending_dns','pending_review')", name: "one_pending_claim_per_profile"
    remove_index :brand_claims, :profile_id, unique: true,
      where: "status IN ('pending_dns','pending_review','approved')", name: "one_active_claim_per_profile"
  end
end
