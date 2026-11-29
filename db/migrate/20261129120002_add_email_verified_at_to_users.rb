# When someone showed the email on their account is theirs: a sign-in link or
# code sent to it, a password reset through it, or Google or GitHub vouching
# for it. Password signup alone doesn't (Devise's confirmable is off).
#
# A support paid as a guest with an email counts as the account's only once
# that email is verified (Support.by_supporter). Before this, anyone could sign
# up with a guest supporter's address and pass as that creator's supporter.
#
# Already proved: fan accounts, which are only made from an emailed sign-in link,
# and Google or GitHub sign-ins, which link only verified addresses.
class AddEmailVerifiedAtToUsers < ActiveRecord::Migration[7.2]
  def up
    add_column :users, :email_verified_at, :datetime
    execute <<~SQL.squish
      UPDATE users SET email_verified_at = created_at
      WHERE provider IS NOT NULL OR onboarding = 'fan'
    SQL
  end

  def down
    remove_column :users, :email_verified_at
  end
end
