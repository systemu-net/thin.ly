# A customer's own domain for short links (go.yourbrand.com) — CUSTOM_DOMAINS.md.
#
# hostname is unique among *proven* domains only (owned_at set), so someone who
# types a domain they don't control can't block its real owner; links point at
# the domain they are shown with, and fall back to thin.ly when it goes away.
class CreateCustomDomains < ActiveRecord::Migration[7.2]
  def change
    create_table :custom_domains do |t|
      t.references :user, null: false, foreign_key: true
      t.string :hostname, null: false
      t.string :token, null: false
      t.string :status, null: false, default: "pending"
      t.datetime :owned_at
      t.datetime :pointed_at
      t.datetime :secured_at
      t.datetime :live_since
      t.datetime :last_checked_at
      t.datetime :next_check_at
      t.integer :check_failures, null: false, default: 0
      t.jsonb :last_check, null: false, default: {}
      t.boolean :default, null: false, default: false
      t.string :root_url
      t.string :not_found_url
      t.datetime :live_notified_at
      t.datetime :broken_notified_at
      t.timestamps
    end

    add_index :custom_domains, :hostname, unique: true, where: "owned_at IS NOT NULL", name: "index_custom_domains_on_proven_hostname"
    add_index :custom_domains, %i[user_id hostname], unique: true
    add_index :custom_domains, :user_id, unique: true, where: '"default"', name: "index_custom_domains_one_default_per_user"
    add_index :custom_domains, :token, unique: true
    add_index :custom_domains, :next_check_at

    add_reference :links, :custom_domain, foreign_key: { on_delete: :nullify }, index: true
  end
end
