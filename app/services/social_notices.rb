# The bell's notices for follows, likes, comments and replies
# (CREATOR_PAGES.md §3, phase 4). Nobody is told about their own actions.
#
#   follow.new     once per follower, ever: unfollowing and following again
#                  sends nothing new
#   post.liked     one per post, "Anna and 41 others liked your post"; each
#                  new like brings it back to the top, unread
#   comment.new    to the creator, for each comment or reply by someone else
#   comment.reply  to whoever wrote the comment being answered; when that's
#                  the creator, they get this one instead of comment.new
#   comment.held   one per page, "3 comments are waiting for your review",
#                  for comments with the creator's hidden words. It never
#                  quotes them, and goes once nothing is left to review.
#
# Comment and reply notices also queue the email about them (ActivityEmails).
# Notices have no foreign key to what they're about, so whatever deletes a
# comment, post or account clears its notices here first.
module SocialNotices
  KINDS = %w[follow.new post.liked comment.new comment.reply comment.held].freeze
  COMMENT_KINDS = %w[comment.new comment.reply].freeze

  module_function

  def followed!(profile, by:)
    return if profile.user_id == by.id

    Notification.deliver!(recipient: profile.user, kind: "follow.new", subject: by, actor: by, data: person(by))
  end

  def liked!(post, by:)
    creator = post.profile.user
    return if creator.id == by.id

    data = person(by).merge("post_code" => post.code, "handle" => post.profile.handle,
                            "count" => Post.where(id: post.id).pick(:likes_count).to_i)
    notice = Notification.find_by(recipient: creator, kind: "post.liked", subject: post)
    return Notification.deliver!(recipient: creator, kind: "post.liked", subject: post, actor: by, data: data) unless notice
    # Liking, unliking and liking again doesn't keep ringing.
    return notice if notice.actor_id == by.id && notice.created_at > 1.hour.ago

    # created_at is when it last happened, which is how the bell orders it.
    notice.update!(actor: by, data: data, read_at: nil, created_at: Time.current)
    notice
  end

  # `replying_to`: the comment they pressed Reply on (a reply itself, maybe).
  def commented!(comment, replying_to: nil)
    author = comment.user
    creator = comment.post.profile.user
    answered = replying_to&.user
    told = []
    told << deliver_comment!(answered, "comment.reply", comment) if answered && answered.id != author.id
    told << deliver_comment!(creator, "comment.new", comment) if creator.id != author.id && answered&.id != creator.id
    told.each { |notice| ActivityEmails.schedule!(notice.recipient) }
    told
  end

  # A comment held for review: the creator hears there's something waiting,
  # in one notice per page that comes back unread with each new one.
  def held!(comment)
    profile = comment.post.profile
    data = { "handle" => profile.handle }
    notice = Notification.find_by(recipient_id: profile.user_id, kind: "comment.held", subject: profile)
    return Notification.deliver!(recipient: profile.user, kind: "comment.held", subject: profile, data: data) unless notice

    notice.update!(data: data, read_at: nil, created_at: Time.current)
    notice
  end

  # A held comment the creator showed: whoever it answers hears about it now
  # (the creator, who showed it, doesn't need telling).
  def approved!(comment)
    answered = comment.parent&.user
    return [] unless answered && answered.id != comment.user_id && answered.id != comment.post.profile.user_id

    notice = deliver_comment!(answered, "comment.reply", comment)
    ActivityEmails.schedule!(answered)
    [ notice ]
  end

  # Once nothing is waiting for review, the notice saying so goes.
  def reviewed!(profile)
    return if PostComments.held_count(profile).positive?

    Notification.where(recipient_id: profile.user_id, kind: "comment.held", subject: profile).delete_all
  end

  def forget_comments!(ids)
    ids = Array(ids)
    return if ids.empty?

    Notification.where(subject_type: "Comment", subject_id: ids).delete_all
  end

  def forget_post!(post)
    Notification.where(subject: post).delete_all
    Notification.where(subject_type: "Comment", subject_id: post.comments.select(:id)).delete_all
  end

  # A leaving account: every notice about what they did, so nothing quotes
  # them after they've gone.
  def forget_user!(user)
    Notification.where(actor_id: user.id, kind: KINDS).delete_all
  end

  # Two people who have just blocked each other.
  def forget_between!(one, other)
    Notification.where(kind: KINDS, recipient_id: one.id, actor_id: other.id)
                .or(Notification.where(kind: KINDS, recipient_id: other.id, actor_id: one.id))
                .delete_all
  end

  def deliver_comment!(recipient, kind, comment)
    post = comment.post
    Notification.deliver!(
      recipient: recipient, kind: kind, subject: comment, actor: comment.user,
      data: person(comment.user).merge("excerpt" => comment.excerpt(120), "post_code" => post.code,
                                       "handle" => post.profile.handle, "thread_id" => comment.thread_id)
    )
  end

  # The name and handle as they were, for the notice's words.
  def person(user)
    profile = user.profile
    { "name" => CommentPresenter.name_of(user), "handle" => profile&.handle }
  end
end
