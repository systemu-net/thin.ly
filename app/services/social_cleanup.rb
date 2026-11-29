# What a block undoes (CREATOR_PAGES.md §11, phase 4). Blocking works both
# ways, so each side loses its follow of the other's page, its likes and
# comments on the other's posts, and the notices between them. Saves stay:
# they're private, and a public page stays public.
module SocialCleanup
  module_function

  def between!(one, other)
    disconnect!(one, other)
    disconnect!(other, one)
    SocialNotices.forget_between!(one, other)
  end

  # `person`'s follow of, likes on and comments on `owner`'s page.
  def disconnect!(person, owner)
    profile = owner.profile
    return unless profile

    Engagement.unfollow!(person, profile)
    posts = profile.posts.select(:id)
    likes = PostLike.where(user_id: person.id, post_id: posts)
    liked = likes.pluck(:post_id)
    likes.delete_all
    SocialCounts.refresh_posts!(liked)
    PostComments.remove_all!(Comment.where(user_id: person.id, post_id: posts), by: nil)
  end
end
