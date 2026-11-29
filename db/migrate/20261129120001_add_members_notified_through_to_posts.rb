# How far MemberPostEmailJob got through a members-only post's members: the id
# of the last membership whose email was queued. A retry after a failure part
# way resumes after it, instead of skipping everyone left (members_notified_at
# is now set only once every eligible member has been handled).
class AddMembersNotifiedThroughToPosts < ActiveRecord::Migration[7.2]
  def change
    add_column :posts, :members_notified_through, :bigint
  end
end
