# The weekly results email: which emails a customer has turned off
# (`email_preferences`, e.g. { "weekly_results" => false }) and when the last
# weekly results went out, so a quiet account is not written to every week.
class AddWeeklyResultsToUsers < ActiveRecord::Migration[7.2]
  def change
    add_column :users, :email_preferences, :jsonb, null: false, default: {}
    add_column :users, :last_weekly_results_at, :datetime
  end
end
