# The JSON for a comment (CREATOR_PAGES.md §1, phase 4). The writer's name and
# photo; their page linked only when it's a public page (fans' are private);
# "Creator" when the post's creator wrote it. No queries per comment: the
# list preloads user and profile, and the creator's tick comes from the page.
module CommentPresenter
  module_function

  def name_of(user)
    profile = user.profile
    profile&.display_name.presence || profile&.handle || "Someone"
  end

  def json(comment, creator_id:, viewer:, creator_verified: false)
    user = comment.user
    profile = user.profile
    creator = user.id == creator_id
    {
      id: comment.id,
      body: comment.body,
      parent_id: comment.parent_id,
      replies_count: comment.replies_count,
      created_at: comment.created_at.iso8601,
      author: {
        name: name_of(user),
        handle: profile&.handle,
        avatar_url: user.avatar.present? ? user.avatar.url : nil,
        verified: creator ? creator_verified : profile&.verified_badge? == true,
        official_organization: profile&.official_brand&.name,
        creator: creator,
        href: profile&.is_public? && profile.handle.present? ? "/@#{profile.handle}" : nil
      },
      mine: viewer.present? && viewer.id == user.id,
      # The creator removes other people's comments on their posts; their own
      # they delete like anyone else.
      can_remove: viewer.present? && viewer.id == creator_id && !creator,
      # A held comment (only its writer sees it in the list) can't be answered.
      replyable: comment.visible?
    }
  end

  # A held comment in the creator's review list: which hidden words held it,
  # and which post it's on.
  def held_json(comment, creator_id:, viewer:, creator_verified: false)
    post = comment.post
    photo = post.photos.first
    json(comment, creator_id: creator_id, viewer: viewer, creator_verified: creator_verified).merge(
      held_for: comment.held_for,
      # Held by thin.ly's list of common offensive words (not quoted).
      held_offensive: comment.held_offensive,
      post: {
        code: post.code,
        caption: post.caption.to_s.squish.truncate(80).presence,
        # Only the creator sees this list, members-only photos included.
        cover: photo&.url("grid")
      }
    )
  end
end
