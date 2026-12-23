class CreateProfilePhotos < ActiveRecord::Migration[8.1]
  def change
    create_table :profile_photos do |t|
      t.references :user, null: false, index: false, foreign_key: true
      t.string :storage_key, null: false
      t.datetime :uploaded_at, null: false
      t.timestamps
      t.index [ :user_id, :id ]
      t.index :storage_key, unique: true
    end
  end
end
