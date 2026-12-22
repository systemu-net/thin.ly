class CreateMediaFileCleanups < ActiveRecord::Migration[8.1]
  def change
    # The asset and its owner may already be gone when cleanup can run.
    create_table :media_file_cleanups do |t|
      t.bigint :media_asset_id, null: false, index: { unique: true }
      t.string :upload_key, null: false
      t.string :variant_keys, array: true, null: false, default: []
      t.timestamps
    end
  end
end
