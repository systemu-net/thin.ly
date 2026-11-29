# The email about new comments and replies (CREATOR_PAGES.md §3, phase 4): at
# most one an hour per person, carrying only what they haven't already seen
# in the bell.
#
# Each comment or reply notice calls schedule!. The first email goes
# FIRST_DELAY after it, so a burst of comments arrives as one; after that,
# never sooner than GAP after the last. `users.activity_email_due_at` holds
# the one pending send, so a busy post queues one job, not one per comment.
#
# On unless they switch it off: Settings → Billing → Emails, their corner
# (fans), or the one-click stop link in the email (CommentEmailsController).
module ActivityEmails
  PREFERENCE = "comments".freeze
  FIRST_DELAY = 5.minutes
  GAP = 1.hour
  # A pending send this overdue was lost (a worker died): the next notice may
  # claim the slot again.
  STALE = 1.hour
  # Older unread notices aren't news any more.
  WINDOW = 3.days
  MAX_ITEMS = 5

  module_function

  def wanted_by?(user)
    user.email.present? && user.email_preferences.to_h[PREFERENCE] != false
  end

  def set_wanted!(user, on)
    user.update_columns(email_preferences: user.email_preferences.to_h.merge(PREFERENCE => on ? true : false))
  end

  def schedule!(user, now: Time.current)
    return false unless wanted_by?(user)

    last = User.where(id: user.id).pick(:activity_emailed_at)
    at = [ now + FIRST_DELAY, last ? last + GAP : now ].max
    claimed = User.where(id: user.id)
                  .where("activity_email_due_at IS NULL OR activity_email_due_at < ?", now - STALE)
                  .update_all(activity_email_due_at: at) == 1
    ActivityEmailJob.perform_at(at.to_f, user.id) if claimed
    claimed
  end

  # The job, when its time comes. => true when an email went.
  def deliver_due!(user, now: Time.current)
    notices = pending(user, now)
    if notices.empty? || !wanted_by?(user)
      User.where(id: user.id).update_all(activity_email_due_at: nil)
      return false
    end

    User.where(id: user.id).update_all(activity_email_due_at: nil, activity_emailed_at: now)
    ActivityMailer.with(user_id: user.id, notification_ids: notices.map(&:id)).digest.deliver_now
    Notification.where(id: notices.map(&:id)).update_all(emailed_at: now)
    # Anything that came in while this one was going out takes the next slot.
    schedule!(user, now: now) if pending(user, now).any?
    true
  end

  def pending(user, now = Time.current)
    user.notifications.unread.where(kind: SocialNotices::COMMENT_KINDS, emailed_at: nil)
        .where("notifications.created_at > ?", now - WINDOW).newest_first.limit(50).to_a
  end

  def token_for(user)
    verifier.generate(user.id, purpose: :comment_emails)
  end

  def user_for(token)
    id = verifier.verified(token.to_s, purpose: :comment_emails)
    id && User.find_by(id: id)
  end

  def verifier
    @verifier ||= ActiveSupport::MessageVerifier.new(
      Rails.application.key_generator.generate_key("thinly comment emails", 32),
      digest: "SHA256", serializer: JSON, url_safe: true
    )
  end
end
