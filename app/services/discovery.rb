# Finding creators and posts (CREATOR_PAGES.md, Phase 6): search for
# creators by name or @handle and for #tags as you type, and a tag's own page
# of posts, newest first.
#
# Only what anyone could already open turns up: public pages (a fan's page is
# private, so fans never do), and posts published on public pages with posts
# switched on. A members-only post shows as its blur, as on the creator's
# page. Nothing turns up across a block, whichever side made it.
module Discovery
  PEOPLE = 8
  TAGS = 8
  POPULAR = 12
  TAG_PAGE = 24
  QUERY_LIMIT = 50
  # Post::TAG_PATTERN's word: a letter, then letters, digits or _.
  TAG_NAME = /\A[[:alpha:]][[:alnum:]_]{0,49}\z/

  module_function

  # Public pages with posts switched on (PublicPosts.visible?, in SQL).
  def posting_profiles
    scope = Profile.public_profiles
    Profile.features_for_everyone.include?("posts") ? scope : scope.where("profiles.features @> ?", [ "posts" ].to_json)
  end

  # Posts anyone can find: published, on a public page with posts on.
  def findable_posts
    Post.published.where(profile_id: posting_profiles.select(:id))
  end

  # "#anim" looks for tags only, "@mar" for people only; anything else for both.
  # An empty search gets the tags most used lately.
  def search(query, viewer: nil)
    text = query.to_s.unicode_normalize(:nfkc).downcase.squish.first(QUERY_LIMIT)
    return { people: [], tags: [], popular_tags: popular_tags } if text.delete_prefix("#").delete_prefix("@").empty?

    {
      people: text.start_with?("#") ? [] : people(text.delete_prefix("@"), viewer),
      tags: text.start_with?("@") ? [] : tags(text.delete_prefix("#"))
    }
  rescue ArgumentError, Encoding::CompatibilityError
    { people: [], tags: [] }
  end

  # Handle first: exact, then starting with it, then the name containing it,
  # then a near miss on the handle; better-followed pages first among equals.
  PEOPLE_MATCH = <<~SQL.squish.freeze
    lower(profiles.handle) LIKE :starts
    OR lower(coalesce(profiles.display_name, '')) LIKE :contains
    OR similarity(lower(profiles.handle), :text) > 0.4
  SQL
  PEOPLE_ORDER = <<~SQL.squish.freeze
    (lower(profiles.handle) = ?) DESC, (lower(profiles.handle) LIKE ?) DESC,
    (lower(coalesce(profiles.display_name, '')) LIKE ?) DESC, profiles.followers_count DESC, profiles.id ASC
  SQL

  def people(text, viewer)
    starts = "#{Profile.sanitize_sql_like(text)}%"
    contains = "%#{Profile.sanitize_sql_like(text)}%"
    scope = Profile.public_profiles.includes(:user).where(PEOPLE_MATCH, starts: starts, contains: contains, text: text)
    scope = scope.where.not(user_id: blocked_ids(viewer)) if viewer
    order = Profile.sanitize_sql_array([ PEOPLE_ORDER, text, starts, starts ])
    VerifiedBadges.preload(scope.order(Arel.sql(order)).limit(PEOPLE).to_a)
  end

  # Tags starting with it (then containing it), with how many findable posts
  # carry each; tags only on posts nobody can see don't turn up.
  def tags(text)
    name = text.gsub(/[^[:alnum:]_]/, "")
    return [] if name.empty?

    starts = "#{Tag.sanitize_sql_like(name)}%"
    contains = "%#{Tag.sanitize_sql_like(name)}%"
    candidates = Tag.where("tags.name LIKE ?", starts).limit(60).pluck(:id, :name) +
                 Tag.where("tags.name LIKE ? AND tags.name NOT LIKE ?", contains, starts).limit(40).pluck(:id, :name)
    counts = counts_for(candidates.map(&:first))
    candidates.filter_map { |id, tag| counts[id] && { name: tag, posts_count: counts[id] } }
              .sort_by { |tag| [ tag[:name] == name ? 0 : 1, tag[:name].start_with?(name) ? 0 : 1, -tag[:posts_count], tag[:name] ] }
              .first(TAGS)
  end

  # The tags on the most findable posts of the last 30 days.
  def popular_tags
    counts = PostTag.joins(:post).merge(findable_posts.where("posts.published_at > ?", 30.days.ago))
                    .group(:tag_id).order(Arel.sql("COUNT(*) DESC")).limit(POPULAR).count
    names = Tag.where(id: counts.keys).pluck(:id, :name).to_h
    counts.map { |id, count| { name: names[id], posts_count: count } }
  end

  # => { name:, posts: [Post], next_cursor:, count: }, or nil for a name that
  # can't be a tag. An unused tag has no posts yet rather than being missing.
  def tag_page(raw, viewer: nil, cursor: nil, limit: TAG_PAGE)
    name = raw.to_s.unicode_normalize(:nfkc).delete_prefix("#").downcase
    return nil unless name.match?(TAG_NAME)

    tag = Tag.find_by(name: name)
    return { name: name, posts: [], next_cursor: nil, count: 0 } unless tag

    scope = findable_posts.joins(:post_tags).where(post_tags: { tag_id: tag.id })
    scope = scope.where.not(profile_id: Profile.where(user_id: blocked_ids(viewer)).select(:id)) if viewer
    count = scope.count
    after = PublicPosts.decode(cursor)
    page = scope.newest_first.includes(:photos, :min_tier, profile: :user)
    page = page.where("(posts.published_at, posts.id) < (?, ?)", after[0], after[1]) if after
    rows, next_cursor = CursorPaging.page(page.limit(limit + 1).to_a, limit) { |last| PublicPosts.encode(last) }
    { name: name, posts: rows, next_cursor: next_cursor, count: count }
  rescue ArgumentError, Encoding::CompatibilityError
    nil
  end

  def counts_for(tag_ids)
    return {} if tag_ids.empty?

    PostTag.where(tag_id: tag_ids).joins(:post).merge(findable_posts).group(:tag_id).count
  end

  # Everyone this viewer blocked or was blocked by.
  def blocked_ids(viewer)
    Block.where(blocker_id: viewer.id).pluck(:blocked_id) | Block.where(blocked_id: viewer.id).pluck(:blocker_id)
  end
end
