# The Idempotency-Key header on creating posts and photos through the API: a
# retry with the same key gets the first answer back instead of making a
# second post. Kept for a day (IdempotencyKey::LIFETIME).
class CreateIdempotencyKeys < ActiveRecord::Migration[7.2]
  def change
    create_table :idempotency_keys do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :scope, null: false
      t.string :key, null: false
      t.string :fingerprint, null: false
      t.integer :response_status
      t.text :response_body
      t.timestamps
    end

    add_index :idempotency_keys, %i[user_id scope key], unique: true
    add_index :idempotency_keys, %i[user_id created_at]
  end
end
