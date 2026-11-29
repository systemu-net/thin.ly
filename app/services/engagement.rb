# Liking, saving and following (CREATOR_PAGES.md §1, §3, phase 4).
#
# One row per person and thing, inserted with ON CONFLICT DO NOTHING, so a
# double tap or two tabs racing count once. A counter moves only when a row
# was really made or removed, in the same transaction, and never below zero.
# SocialCounts re-counts them nightly all the same.
#
# Whether someone may do it is PostEngagement's question; this only does it.
module Engagement
  # Constant SQL, one per counter: nothing here comes from a request.
  COUNTERS = {
    likes: [ Post, "likes_count = GREATEST(likes_count + ?, 0)" ],
    saves: [ Post, "saves_count = GREATEST(saves_count + ?, 0)" ],
    comments: [ Post, "comments_count = GREATEST(comments_count + ?, 0)" ],
    replies: [ Comment, "replies_count = GREATEST(replies_count + ?, 0)" ],
    followers: [ Profile, "followers_count = GREATEST(followers_count + ?, 0)" ],
    following: [ Profile, "following_count = GREATEST(following_count + ?, 0)" ]
  }.freeze

  module_function

  # => true when this made the like, false when it was already there.
  def like!(post, user)
    made = add!(PostLike, { post_id: post.id, user_id: user.id }, %i[post_id user_id]) { bump!(:likes, post.id, 1) }
    SocialNotices.liked!(post, by: user) if made
    made
  end

  def unlike!(post, user)
    remove!(PostLike.where(post_id: post.id, user_id: user.id)) { |gone| bump!(:likes, post.id, -gone) }
  end

  def save!(post, user)
    add!(PostSave, { post_id: post.id, user_id: user.id }, %i[user_id post_id]) { bump!(:saves, post.id, 1) }
  end

  def unsave!(post, user)
    remove!(PostSave.where(post_id: post.id, user_id: user.id)) { |gone| bump!(:saves, post.id, -gone) }
  end

  def follow!(user, profile)
    made = add!(Follow, { follower_id: user.id, profile_id: profile.id }, %i[follower_id profile_id]) do
      bump!(:followers, profile.id, 1)
      bump!(:following, Profile.where(user_id: user.id).select(:id), 1)
    end
    SocialNotices.followed!(profile, by: user) if made
    made
  end

  def unfollow!(user, profile)
    remove!(Follow.where(follower_id: user.id, profile_id: profile.id)) do |gone|
      bump!(:followers, profile.id, -gone)
      bump!(:following, Profile.where(user_id: user.id).select(:id), -gone)
    end
  end

  # What this person has done to each post, in four queries however many:
  # { post_id => { liked:, saved:, following:, owner: } }. Empty when signed
  # out. `owner`: it's their own post, so no Follow beside their name (posts
  # by many creators, as on a #tag's page, can't go by the page instead).
  def states_for(posts, user)
    posts = Array(posts)
    return {} if user.nil? || posts.empty?

    ids = posts.map(&:id)
    liked = PostLike.where(user_id: user.id, post_id: ids).pluck(:post_id).to_set
    saved = PostSave.where(user_id: user.id, post_id: ids).pluck(:post_id).to_set
    following = Follow.where(follower_id: user.id, profile_id: posts.map(&:profile_id).uniq).pluck(:profile_id).to_set
    own = Profile.where(user_id: user.id).pluck(:id).to_set
    posts.to_h do |post|
      [ post.id, { liked: liked.include?(post.id), saved: saved.include?(post.id),
                   following: following.include?(post.profile_id), owner: own.include?(post.profile_id) } ]
    end
  end

  def bump!(counter, ids, by)
    model, sql = COUNTERS.fetch(counter)
    model.where(id: ids).update_all([ sql, by ])
  end

  # => true when the row was made (and the block ran with it).
  def add!(model, attributes, unique_by)
    now = Time.current
    made = false
    model.transaction do
      result = model.insert_all([ attributes.merge(created_at: now, updated_at: now) ], unique_by: unique_by, returning: %w[id])
      made = result.rows.any?
      yield if made
    end
    made
  end

  # => true when there was a row to remove.
  def remove!(scope)
    gone = 0
    scope.klass.transaction do
      gone = scope.delete_all
      yield gone if gone.positive?
    end
    gone.positive?
  end
end
