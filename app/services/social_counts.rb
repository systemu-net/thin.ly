# The cached counts behind likes, saves, comments and followers (phase 4),
# counted again from the rows themselves.
#
# Engagement and PostComments move the counters as things happen. This puts
# them right where that can't: after a block or a removed comment, after an
# account is deleted (the database cascades its rows without callbacks), and
# nightly for everything (SocialCountsJob). Only rows that are off are written.
module SocialCounts
  POSTS_SQL = <<~SQL.squish.freeze
    UPDATE posts
    SET likes_count = counted.likes, saves_count = counted.saves, comments_count = counted.comments
    FROM (
      SELECT posts.id,
        (SELECT count(*) FROM post_likes WHERE post_likes.post_id = posts.id) AS likes,
        (SELECT count(*) FROM post_saves WHERE post_saves.post_id = posts.id) AS saves,
        (SELECT count(*) FROM comments WHERE comments.post_id = posts.id AND comments.status = 'visible') AS comments
      FROM posts WHERE posts.id IN (:ids)
    ) counted
    WHERE posts.id = counted.id
      AND (posts.likes_count, posts.saves_count, posts.comments_count)
          IS DISTINCT FROM (counted.likes::integer, counted.saves::integer, counted.comments::integer)
  SQL

  REPLIES_SQL = <<~SQL.squish.freeze
    UPDATE comments
    SET replies_count = counted.replies
    FROM (
      SELECT comments.id,
        (SELECT count(*) FROM comments replies WHERE replies.parent_id = comments.id AND replies.status = 'visible') AS replies
      FROM comments WHERE comments.post_id IN (:ids) AND comments.parent_id IS NULL
    ) counted
    WHERE comments.id = counted.id AND comments.replies_count IS DISTINCT FROM counted.replies::integer
  SQL

  PROFILES_SQL = <<~SQL.squish.freeze
    UPDATE profiles
    SET followers_count = counted.followers, following_count = counted.following
    FROM (
      SELECT profiles.id,
        (SELECT count(*) FROM follows WHERE follows.profile_id = profiles.id) AS followers,
        (SELECT count(*) FROM follows WHERE follows.follower_id = profiles.user_id) AS following
      FROM profiles WHERE profiles.id IN (:ids)
    ) counted
    WHERE profiles.id = counted.id
      AND (profiles.followers_count, profiles.following_count)
          IS DISTINCT FROM (counted.followers::integer, counted.following::integer)
  SQL

  BATCH = 500

  module_function

  # => how many rows were put right.
  def refresh!(post_ids: [], profile_ids: [])
    refresh_posts!(post_ids) + refresh_profiles!(profile_ids)
  end

  def refresh_posts!(ids)
    run(POSTS_SQL, ids) + run(REPLIES_SQL, ids)
  end

  def refresh_profiles!(ids)
    run(PROFILES_SQL, ids)
  end

  # Every post and page, a batch at a time.
  def refresh_all!
    fixed = 0
    Post.in_batches(of: BATCH) { |batch| fixed += refresh_posts!(batch.pluck(:id)) }
    Profile.in_batches(of: BATCH) { |batch| fixed += refresh_profiles!(batch.pluck(:id)) }
    fixed
  end

  # What someone's rows count towards, read before their account goes: the
  # posts they liked, saved or commented on, and the pages they follow.
  def touched_by(user)
    post_ids = PostLike.where(user_id: user.id).pluck(:post_id) |
               PostSave.where(user_id: user.id).pluck(:post_id) |
               Comment.where(user_id: user.id).distinct.pluck(:post_id)
    { post_ids: post_ids, profile_ids: Follow.where(follower_id: user.id).pluck(:profile_id) }
  end

  def run(sql, ids)
    ids = Array(ids).compact.uniq
    return 0 if ids.empty?

    ids.each_slice(BATCH).sum do |slice|
      ActiveRecord::Base.connection.exec_update(ActiveRecord::Base.sanitize_sql_array([ sql, { ids: slice } ]), "SocialCounts")
    end
  end
end
