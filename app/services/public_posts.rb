# What visitors see of a creator's posts (CREATOR_PAGES.md §1, phase 2): the
# grid a page at a time, the highlights and, for the viewer, the posts either
# side of one.
#
# The grid is newest first. Up to three pinned posts lead the first page and
# are left out of the pages after it. Paging is by cursor, (published_at, id),
# which the partial index on published posts answers directly.
module PublicPosts
  module_function

  PAGE_SIZE = 24

  def visible?(profile)
    profile&.is_public? && profile.posts_enabled?
  end

  # The page's owner sees their own posts on it while the page is private.
  def visible_to?(profile, viewer)
    return true if visible?(profile)

    profile.present? && profile.posts_enabled? && viewer.present? && viewer.id == profile.user_id
  end

  def scope(profile)
    profile.posts.published
  end

  # `access` (PostAccess) decides which members-only tiles open for this
  # visitor; without it they're all locked.
  def page(profile, cursor: nil, limit: PAGE_SIZE, access: nil, viewer: nil, exclusives: false)
    after = decode(cursor)
    posts = scope(profile)
    posts = posts.where(audience: "members") if exclusives
    # :min_tier: a member's tiles are checked against each post's tier.
    pinned = after ? [] : posts.where.not(pinned_at: nil).order(pinned_at: :desc).includes(:photos, :min_tier).limit(Post::MAX_PINNED).to_a
    stream = posts.where(pinned_at: nil).newest_first.includes(:photos, :min_tier)
    stream = stream.where("(posts.published_at, posts.id) < (?, ?)", after[0], after[1]) if after
    rows = stream.limit(limit + 1).to_a
    more = rows.size > limit
    rows = rows.first(limit)
    visible = (pinned + rows).select { |post| !post.members_only? || access&.can_see?(post) }
    counts = Engagement.reaction_counts_for(visible)
    choices = Engagement.reactions_for(visible, viewer)
    tile = lambda do |post|
      PostPresenter.tile(post, access: access, reactions: counts.fetch(post.id, {}), viewer_reaction: choices[post.id])
    end
    {
      pinned: pinned.map(&tile),
      posts: rows.map(&tile),
      next_cursor: more ? encode(rows.last) : nil
    }
  end

  def find(profile, code)
    scope(profile).includes(:photos, :min_tier, link: :custom_domain).find_by(code: code.to_s)
  end

  # The codes of the posts just newer and just older, for the viewer's arrows
  # and the phone's scroll — in plain time order, pins aside.
  def neighbours(profile, post)
    base = scope(profile)
    newer = base.where("(posts.published_at, posts.id) > (?, ?)", post.published_at, post.id)
                .order(published_at: :asc, id: :asc).pick(:code)
    older = base.where("(posts.published_at, posts.id) < (?, ?)", post.published_at, post.id)
                .newest_first.pick(:code)
    { newer: newer, older: older }
  end

  # Highlights with something in them, in the creator's order.
  def highlights(profile)
    profile.collections.includes(:cover_media_asset).filter_map do |collection|
      count = collection.visible_posts.count
      next if count.zero?

      cover = collection.cover
      # A members-only photo never fronts a highlight, only its blur.
      { id: collection.id, title: collection.title, count: count,
        cover: cover && { src: cover.private? ? nil : cover.url("grid"), placeholder: cover.placeholder, color: cover.dominant_color } }
    end
  end

  def highlight(profile, id, access: nil)
    collection = profile.collections.find_by(id: id)
    return nil unless collection

    posts = collection.visible_posts.includes(:photos, :min_tier).to_a
    return nil if posts.empty?

    { id: collection.id, title: collection.title, posts: posts.map { |post| PostPresenter.tile(post, access: access) } }
  end

  def encode(post)
    Base64.urlsafe_encode64("#{post.published_at.utc.iso8601(6)}|#{post.id}", padding: false)
  end

  # => [time, id], or nil for no cursor or one that isn't ours.
  def decode(cursor)
    return nil if cursor.blank?

    time, id = Base64.urlsafe_decode64(cursor.to_s).split("|", 2)
    [ Time.iso8601(time), Integer(id) ]
  rescue ArgumentError, TypeError
    nil
  end
end
