# What happened that a person should know about ("Anna supported you"). Phase 1
# writes them for new supporters; follows, likes and comments join in phase 4.
class CreateNotifications < ActiveRecord::Migration[7.2]
  def change
    create_table :notifications do |t|
      t.references :recipient, null: false, index: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :actor, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :kind, null: false
      t.references :subject, polymorphic: true, index: false
      t.jsonb :data, null: false, default: {}
      t.datetime :read_at
      t.timestamps
    end
    add_index :notifications, [ :recipient_id, :created_at ]
    add_index :notifications, [ :recipient_id, :read_at ]
    # One notice per thing that happened, however many times it is reported.
    add_index :notifications, [ :recipient_id, :kind, :subject_type, :subject_id ],
              unique: true, name: "index_notifications_once_per_subject"
  end
end
