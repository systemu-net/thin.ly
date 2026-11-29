# The email about new comments and replies goes at most once an hour per
# person (ActivityEmails): when the next one is due, when the last one went,
# and which notices it has already carried.
class AddActivityEmailColumns < ActiveRecord::Migration[7.2]
  def change
    add_column :notifications, :emailed_at, :datetime
    add_column :users, :activity_email_due_at, :datetime
    add_column :users, :activity_emailed_at, :datetime
  end
end
