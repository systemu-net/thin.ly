# A draft that goes out at this time once its photos are ready
# (PendingSchedule). MCP's create_post leaves one when the photos it brought
# in from links are still being prepared; it schedules itself when the last
# one is done.
class AddScheduleWhenReadyAtToPosts < ActiveRecord::Migration[7.2]
  def change
    add_column :posts, :schedule_when_ready_at, :datetime
  end
end
