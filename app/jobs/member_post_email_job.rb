# Emails a members-only post to the members it's for, once (CREATOR_PAGES.md
# §3, phase 3). Members who stopped these emails, and those whose membership
# doesn't reach the post's tier, are skipped.
#
# Progress is kept per member: after each email is queued, the post records the
# membership it reached (members_notified_through), and only once all of them
# are done does it count as notified (members_notified_at). A failure part way
# raises, Sidekiq retries, and the retry resumes after the last member reached,
# so nobody is skipped. At worst, one member whose email was queued just before
# a crash gets it twice. One job works on a post at a time.
class MemberPostEmailJob < ApplicationJob
  queue_as :default

  def perform(post_id)
    post = Post.find_by(id: post_id)
    return unless post&.published? && post.members_only?
    return if post.members_notified_at

    with_post_lock(post.id) do
      post.reload
      next if post.members_notified_at

      eligible_memberships(post).find_each(start: post.members_notified_through.to_i + 1) do |membership|
        next unless membership.unlocks?(post)

        MembershipMailer.with(membership_id: membership.id, post_id: post.id).new_post.deliver_later
        post.update_columns(members_notified_through: membership.id)
      end
      post.update_columns(members_notified_at: Time.current)
    end
  end

  private

  def eligible_memberships(post)
    post.profile.memberships.current.where(notify_posts: true).includes(:tier)
  end

  # A Postgres advisory lock per post: a second job for the same post (a
  # duplicate enqueue) finds it taken and leaves the work to the first, whose
  # own retries finish it if it fails.
  def with_post_lock(post_id)
    connection = ActiveRecord::Base.connection
    key = "member_post_email:#{post_id}"
    locked = connection.select_value(ActiveRecord::Base.sanitize_sql_array([ "SELECT pg_try_advisory_lock(hashtext(?))", key ]))
    return unless locked

    begin
      yield
    ensure
      connection.select_value(ActiveRecord::Base.sanitize_sql_array([ "SELECT pg_advisory_unlock(hashtext(?))", key ]))
    end
  end
end
