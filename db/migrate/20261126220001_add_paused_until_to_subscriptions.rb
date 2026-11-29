# A customer who would have cancelled can pause instead (no charges, nothing
# switched off) until this date; Stripe resumes billing on its own then.
class AddPausedUntilToSubscriptions < ActiveRecord::Migration[7.2]
  def change
    add_column :subscriptions, :paused_until, :datetime
  end
end
