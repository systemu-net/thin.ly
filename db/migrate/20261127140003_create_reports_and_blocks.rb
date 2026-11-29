# Trust and safety basics before anything public is posted (CREATOR_PAGES.md §11):
# anyone can report a page, and a person can block another.
class CreateReportsAndBlocks < ActiveRecord::Migration[7.2]
  def change
    create_table :reports do |t|
      t.references :reporter, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :subject, polymorphic: true, null: false
      t.string :reason, null: false
      t.text :details
      t.string :status, null: false, default: "open"
      t.references :resolved_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :resolved_at
      t.text :resolution_note
      # A keyed hash of the reporter's address: enough to spot a flood from one
      # place, without keeping anyone's IP.
      t.string :reporter_fingerprint
      t.timestamps
    end
    add_index :reports, [ :status, :created_at ]

    create_table :blocks do |t|
      t.references :blocker, null: false, index: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :blocked, null: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.timestamps
    end
    add_index :blocks, [ :blocker_id, :blocked_id ], unique: true
  end
end
