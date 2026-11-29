# Emails a members-only post to the members it's for, once (CREATOR_PAGES.md
# §3, phase 3). Members who stopped these emails, and those whose membership
# doesn't reach the post's tier, are skipped.
class MemberPostEmailJob < ApplicationJob
  queue_as :default

  def perform(post_id)
    post = Post.find_by(id: post_id)
    return unless post&.published? && post.members_only?

    claimed = Post.where(id: post.id, members_notified_at: nil).update_all(members_notified_at: Time.current)
    return unless claimed == 1

    post.profile.memberships.current.where(notify_posts: true).includes(:tier).find_each do |membership|
      next unless membership.unlocks?(post)

      MembershipMailer.with(membership_id: membership.id, post_id: post.id).new_post.deliver_later
    end
  end
end
