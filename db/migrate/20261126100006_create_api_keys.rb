# Long-lived credentials for the public API, the MCP server and the browser
# extension. Only a SHA-256 digest is stored — the plaintext key is shown once,
# at creation, and can never be recovered from the database.
class CreateApiKeys < ActiveRecord::Migration[7.2]
  def change
    create_table :api_keys do |t|
      t.references :user, null: false, foreign_key: true
      t.string   :name, null: false
      t.string   :token_digest, null: false
      t.string   :token_hint, null: false
      t.string   :access, null: false, default: "full"
      t.datetime :last_used_at
      t.datetime :revoked_at
      t.timestamps
    end

    add_index :api_keys, :token_digest, unique: true
  end
end
