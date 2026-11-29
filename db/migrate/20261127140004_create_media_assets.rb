# Photos for creator pages (CREATOR_PAGES.md §9). The browser uploads the
# original straight to storage; a job makes upright, metadata-free sizes and a
# tiny blurred placeholder, then deletes the original (it may carry GPS data).
class CreateMediaAssets < ActiveRecord::Migration[7.2]
  def change
    create_table :media_assets do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false, default: "image"
      t.string :status, null: false, default: "uploading"
      t.string :visibility, null: false, default: "public"
      t.string :token, null: false
      t.string :content_type, null: false
      t.bigint :byte_size, null: false
      t.integer :width
      t.integer :height
      t.string :dominant_color
      t.text :placeholder
      t.jsonb :variants, null: false, default: {}
      t.jsonb :crop, null: false, default: {}
      t.string :error
      t.datetime :uploaded_at
      t.datetime :processed_at
      t.timestamps
    end
    add_index :media_assets, [ :user_id, :created_at ]
    add_index :media_assets, [ :status, :created_at ]
    add_index :media_assets, :token, unique: true
  end
end
