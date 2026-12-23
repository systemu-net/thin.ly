# Comments and replies on posts (CREATOR_PAGES.md §1, phase 4).
#
# They show straight away, unless they contain one of the creator's hidden
# words or a common offensive word (HiddenWords): then they're held for the
# creator to show or remove.
# A held comment still shows to its writer, who isn't tipped off, and counts
# for nobody else. One level of replies, as on Instagram: answering a reply
# files the answer under the same top comment (the client starts it with
# "@name"); a held comment can't be answered. Top comments come newest first,
# replies oldest first, 20 at a time. Each viewer is spared comments by anyone
# they blocked or who blocked them.
#
# The writer deletes their own outright, replies and all. The post's creator,
# or an admin acting on a report, removes it instead: hidden from everyone,
# kept for the reports queue. Removing a top comment removes its replies.
#
# Who may comment is PostEngagement's question; this only does it.
module PostComments
  PAGE = 20
  DUPLICATE_WINDOW = 10.minutes
  # Invisible characters that only ever hide or reverse text: zero-width
  # space, word joiner, BOM, and the bidi overrides used to spoof. The
  # zero-width joiner stays: emoji are built with it.
  HIDDEN = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F​⁠﻿‪-‮⁦-⁩]/

  class Refused < StandardError; end

  module_function

  # Visible comments and this viewer's own held ones, less anyone this viewer
  # blocked or was blocked by.
  def visible_for(scope, viewer)
    return scope.visible unless viewer

    scope.where(status: "visible").or(scope.where(status: "held", user_id: viewer.id))
         .where.not(user_id: Block.where(blocker_id: viewer.id).select(:blocked_id))
         .where.not(user_id: Block.where(blocked_id: viewer.id).select(:blocker_id))
  end

  # A comment this person can see (to report it, or block its writer): on a
  # published post of a page they may see, a post they can open, and not by
  # someone either of them blocked. A held one only by its writer and the
  # post's creator, who reviews it. => the comment, or nil.
  def find_seen(id, viewer)
    comment = Comment.standing.includes(:user, post: { profile: :user }).find_by(id: id)
    post = comment&.post
    return nil unless post&.published? && PublicPosts.visible_to?(post.profile, viewer)
    return nil unless PostAccess.new(post.profile, viewer).can_see?(post)

    creator = viewer.present? && post.profile.user_id == viewer.id
    return nil if comment.held? && !creator && comment.user_id != viewer&.id
    return nil if viewer && !creator && Block.between?(viewer, comment.user)

    comment
  end

  # What's waiting for a creator's review, newest first; one post's, or all.
  # => { comments: [Comment], next_cursor: }
  def held_on(profile, post: nil, cursor: nil, limit: PAGE)
    scope = held_scope(profile).newest_first.includes({ user: :profile }, post: :photos)
    scope = scope.where(post_id: post.id) if post
    after = CursorPaging.decode(cursor)
    scope = scope.where("(comments.created_at, comments.id) < (?, ?)", after[0], after[1]) if after
    listing(scope, limit)
  end

  def held_count(profile) = held_scope(profile).count

  def held_scope(profile)
    Comment.held.joins(:post).where(posts: { profile_id: profile.id })
  end

  # => { comments: [Comment], next_cursor: }
  def page(post, viewer:, cursor: nil, limit: PAGE)
    scope = visible_for(post.comments.top_level, viewer).newest_first.includes(user: :profile)
    after = CursorPaging.decode(cursor)
    scope = scope.where("(comments.created_at, comments.id) < (?, ?)", after[0], after[1]) if after
    listing(scope, limit)
  end

  def replies(comment, viewer:, cursor: nil, limit: PAGE)
    scope = visible_for(comment.replies, viewer).oldest_first.includes(user: :profile)
    after = CursorPaging.decode(cursor)
    scope = scope.where("(comments.created_at, comments.id) > (?, ?)", after[0], after[1]) if after
    listing(scope, limit)
  end

  # `reply_to`: the comment they pressed Reply on. => the new comment.
  # Raises Refused with words for the person.
  def create!(post, user:, body:, reply_to: nil)
    text = clean(body)
    raise Refused, "Write something first." if text.blank?
    raise Refused, "Comments can be up to #{Comment::BODY_LIMIT.to_fs(:delimited)} characters." if text.length > Comment::BODY_LIMIT
    if post.comments.where(user_id: user.id, body: text).where("created_at > ?", DUPLICATE_WINDOW.ago).exists?
      raise Refused, "You've just posted that."
    end

    parent = reply_to && (reply_to.parent || reply_to)
    # The creator's own words are never held.
    held = post.profile.user_id == user.id ? { words: [], offensive: false } : HiddenWords.check(text, post.profile)
    hold = held[:words].any? || held[:offensive]
    comment = Comment.transaction do
      made = post.comments.create!(
        user: user, body: text, parent: parent,
        status: hold ? "held" : "visible", held_for: held[:words], held_offensive: held[:offensive]
      )
      if made.visible?
        Engagement.bump!(:comments, post.id, 1)
        Engagement.bump!(:replies, parent.id, 1) if parent
      end
      made
    end
    # Held: the creator hears there's something to review, nobody else hears anything.
    comment.held? ? SocialNotices.held!(comment) : SocialNotices.commented!(comment, replying_to: reply_to)
    comment
  end

  # "Show" on a held comment, by the post's creator: out for everyone, and
  # whoever it answers hears about it now.
  def approve!(comment)
    return comment unless comment.held?
    raise Refused, "The comment it answers isn't there anymore, so this reply can't show." if comment.parent && !comment.parent.visible?

    Comment.transaction do
      comment.update!(status: "visible", held_for: [], held_offensive: false)
      Engagement.bump!(:comments, comment.post_id, 1)
      Engagement.bump!(:replies, comment.parent_id, 1) if comment.parent_id
    end
    SocialNotices.approved!(comment)
    SocialNotices.reviewed!(comment.post.profile)
    comment
  end

  # By its writer: gone for good, with its replies.
  def delete!(comment)
    SocialNotices.forget_comments!(thread_ids(comment))
    comment.destroy!
    SocialCounts.refresh_posts!([ comment.post_id ])
    SocialNotices.reviewed!(comment.post.profile) if comment.held?
  end

  # By the post's creator or an admin.
  def remove!(comment, by:)
    remove_all!(Comment.where(id: comment.id), by: by)
  end

  # Every comment in `scope` that isn't down already (shown or held), and the
  # replies under any top comment among them. => the ids of the posts whose
  # counts changed.
  def remove_all!(scope, by:)
    targets = scope.standing.pluck(:id, :post_id, :parent_id, :status)
    return [] if targets.empty?

    tops = targets.select { |_id, _post, parent, _status| parent.nil? }.map(&:first)
    ids = targets.map(&:first) | Comment.standing.where(parent_id: tops).pluck(:id)
    now = Time.current
    Comment.where(id: ids).update_all(status: "removed", removed_at: now, removed_by_id: by&.id, updated_at: now)
    SocialNotices.forget_comments!(ids)
    post_ids = targets.map { |_id, post, _parent, _status| post }.uniq
    SocialCounts.refresh_posts!(post_ids)
    if targets.any? { |*, status| status == "held" }
      Profile.where(id: Post.where(id: post_ids).select(:profile_id)).find_each { |profile| SocialNotices.reviewed!(profile) }
    end
    post_ids
  end

  def thread_ids(comment)
    comment.reply? ? [ comment.id ] : [ comment.id, *Comment.where(parent_id: comment.id).pluck(:id) ]
  end

  # Line breaks kept (at most one blank line in a row), invisible tricks gone.
  def clean(body)
    text = body.to_s
    text = text.unicode_normalize(:nfc) if text.valid_encoding?
    text.gsub(/\r\n?/, "\n").gsub(HIDDEN, "").gsub(/[ \t]+$/, "").gsub(/\n{3,}/, "\n\n").strip
  rescue ArgumentError, Encoding::CompatibilityError
    ""
  end

  def listing(scope, limit)
    rows, cursor = CursorPaging.page(scope.limit(limit + 1).to_a, limit) { |last| CursorPaging.encode(last.created_at, last.id) }
    VerifiedBadges.preload(rows.map { |comment| comment.user.profile })
    { comments: rows, next_cursor: cursor }
  end
end
