class CreateMediaSafetyCases < ActiveRecord::Migration[8.1]
  def change
    # Deliberately not cascading: creator deletion must not erase an incident
    # or prevent a pending preservation job from locating its source.
    create_table :media_safety_cases do |t|
      t.bigint :media_asset_id, null: false
      t.bigint :user_id, null: false
      t.string :upload_key, null: false
      t.string :signal, null: false
      t.string :provider_reference, null: false
      t.datetime :uploaded_at
      t.datetime :preserved_at
      t.datetime :alerted_at
      t.datetime :source_removed_at
      t.timestamps
      t.index :media_asset_id, unique: true
    end
  end
end
