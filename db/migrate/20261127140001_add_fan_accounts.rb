# Creator pages, phase 1 (CREATOR_PAGES.md): people who sign up from a
# creator's page to support, follow or report get a light "fan" account, and
# sign in with an emailed code or link instead of a password.
class AddFanAccounts < ActiveRecord::Migration[7.2]
  def change
    # "creator": the link product and a public page. "fan": no links, no Stripe
    # customer, a private profile, until they choose to make their own page.
    add_column :users, :onboarding, :string, null: false, default: "creator"
    add_index :users, :onboarding

    # One emailed way in: a link and a 6-digit code, both single-use, 15 minutes.
    # Only digests are stored. The account itself is created when a link is
    # used, so a mistyped address never becomes an account.
    create_table :sign_in_links do |t|
      t.string :email, null: false
      t.references :user, foreign_key: { on_delete: :cascade }
      t.string :token_digest, null: false
      t.string :code_digest, null: false
      t.integer :attempts, null: false, default: 0
      t.datetime :expires_at, null: false
      t.datetime :used_at
      t.string :name
      t.string :return_to
      t.jsonb :attribution
      t.boolean :terms_accepted, null: false, default: false
      t.string :requested_ip
      t.timestamps
    end
    add_index :sign_in_links, :token_digest, unique: true
    add_index :sign_in_links, [ :email, :created_at ]

    # Who supported, when they were signed in: blocks and "creators you support".
    add_reference :supports, :supporter_user, foreign_key: { to_table: :users, on_delete: :nullify }
    # The creator's "you have a new supporter" email goes out once.
    add_column :supports, :creator_notified_at, :datetime
  end
end
