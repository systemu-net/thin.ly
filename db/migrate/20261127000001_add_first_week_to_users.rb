# The first week of a new account:
#   first_click_at        — when one of their links got its first click from a
#                           real person (the moment thin.ly proves itself), so
#                           the "your first click!" email goes out exactly once
#   getting_started_hidden_at — they closed the getting-started guide
#
# Accounts that already had human clicks are backfilled with their first one,
# so nobody gets a "first click" email for their thousandth.
class AddFirstWeekToUsers < ActiveRecord::Migration[7.2]
  def up
    add_column :users, :first_click_at, :datetime
    add_column :users, :getting_started_hidden_at, :datetime

    execute <<~SQL.squish
      UPDATE users SET first_click_at = firsts.first_at
      FROM (
        SELECT links.user_id, MIN(clicks.created_at) AS first_at
        FROM clicks INNER JOIN links ON links.id = clicks.link_id
        WHERE clicks.is_bot IS NOT TRUE
        GROUP BY links.user_id
      ) AS firsts
      WHERE users.id = firsts.user_id
    SQL
  end

  def down
    remove_column :users, :getting_started_hidden_at
    remove_column :users, :first_click_at
  end
end
