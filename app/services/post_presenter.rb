# The JSON shapes for posts (CREATOR_PAGES.md §1–2, phase 2).
#
#   tile    one square of the public grid: the 4:5 cut of the first photo
#   full    the post viewer: every photo at every size, the caption, links
#   studio  the creator's own view, with the numbers each post brought
module PostPresenter
  module_function

  # A members-only post someone can't see shows only its blurred placeholder
  # (public by design, ~160 bytes) and what it takes to join; no address of
  # the photo itself, signed or not (phase 3).
  def tile(post, access: nil, reactions: nil, viewer_reaction: nil)
    photo = post.photos.first
    locked = post.members_only? && !access&.can_see?(post)
    {
      code: post.code,
      photos_count: post.photos_count,
      video_duration_ms: photo&.duration_ms,
      text_preview: (post.caption&.squish&.truncate(180) unless photo || locked),
      public_preview: locked ? post.public_preview : nil,
      pinned: post.pinned?,
      aspect: post.aspect,
      published_at: post.published_at&.iso8601,
      members_only: post.members_only?,
      locked: locked,
      likes_count: post.likes_count,
      comments_count: post.comments_count,
      **(locked || !reactions ? {} : { reaction_counts: reactions, viewer_reaction: viewer_reaction }),
      cover: photo && {
        src: locked ? nil : photo.url("grid"),
        width: MediaAsset::GRID[0],
        height: MediaAsset::GRID[1],
        placeholder: photo.placeholder,
        color: photo.dominant_color,
        alt: locked ? "Members-only post by @#{post.profile.handle}" : alt_for(post, photo, 0)
      }
    }
  end

  # Phase 4: `state` is what this visitor has done ({ liked:, saved:,
  # following: }; nil when signed out) and `comment_rule` whether they may
  # comment (PostEngagement#comment_rule).
  def full(post, profile:, neighbours: {}, access: nil, state: nil, reactions: {}, comment_rule: nil, support: nil)
    locked = post.members_only? && !access&.can_see?(post)
    {
      code: post.code,
      caption: locked ? nil : post.caption,
      tags: locked ? [] : post.extracted_tags,
      aspect: post.aspect,
      pinned: post.pinned?,
      published_at: post.published_at&.iso8601,
      url: post.page_url,
      short_url: post.short_url,
      members_only: post.members_only?,
      locked: locked,
      public_preview: locked ? post.public_preview : nil,
      join: locked ? access&.offer_for(post, support: support) : nil,
      viewer_membership_id: locked ? access&.membership&.id : nil,
      photos: post.photos.each_with_index.map { |photo, index| locked ? locked_photo_json(post, photo) : photo_json(post, photo, index) },
      support: {
        ask: post.ask_for_support?,
        supporters_count: post.show_support_count? ? post.supporters_count : nil
      },
      author: author(profile),
      newer_code: neighbours[:newer],
      older_code: neighbours[:older],
      likes_count: post.likes_count,
      comments_count: post.comments_count,
      comments: { mode: post.comments_mode, rule: comment_rule },
      reaction_counts: locked ? nil : reactions,
      viewer: state
    }
  end

  def locked_photo_json(post, photo)
    {
      id: photo.id, width: photo.width, height: photo.height, src: nil, srcset: nil,
      placeholder: photo.placeholder, color: photo.dominant_color,
      alt: "Members-only photo by @#{post.profile.handle}", focal_x: photo.focal_x, focal_y: photo.focal_y
    }
  end

  def studio(post, stats: {})
    {
      id: post.id,
      code: post.code,
      status: post.status,
      caption: post.caption,
      aspect: post.aspect,
      audience: post.audience,
      public_preview: post.public_preview,
      min_tier_id: post.min_tier_id,
      pinned: post.pinned?,
      ask_for_support: post.ask_for_support?,
      show_support_count: post.show_support_count?,
      comments_mode: post.comments_mode,
      published_at: post.published_at&.iso8601,
      scheduled_at: post.scheduled_at&.iso8601,
      # A draft that goes out at this time once its photos are ready (PendingSchedule).
      schedule_when_ready_at: post.schedule_when_ready_at&.iso8601,
      updated_at: post.updated_at.iso8601,
      url: post.code && post.page_url,
      short_url: post.short_url,
      photos: post.photos.map(&:api_json),
      collection_ids: post.collection_posts.map(&:collection_id),
      stats: stats.presence || empty_stats
    }
  end

  # One post on the creator's calendar (Phase 6): when it went out or will,
  # its first photo, and what it has brought so far.
  def calendar(post, stats: {})
    photo = post.photos.first
    photo = nil unless photo&.ready?
    {
      id: post.id,
      code: post.code,
      status: post.status,
      at: (post.scheduled? ? post.scheduled_at : post.published_at)&.iso8601,
      caption: post.caption,
      photos_count: post.photos_count,
      video_duration_ms: photo&.duration_ms,
      members_only: post.members_only?,
      pinned: post.pinned?,
      url: post.code && post.page_url,
      cover: photo && {
        src: photo.url("grid"),
        placeholder: photo.placeholder,
        color: photo.dominant_color,
        alt: alt_for(post, photo, 0)
      },
      stats: stats.presence || empty_stats
    }
  end

  def photo_json(post, photo, index)
    {
      id: photo.id,
      kind: photo.kind,
      video_url: photo.video? ? photo.url("playback") : nil,
      duration_ms: photo.duration_ms,
      width: photo.width,
      height: photo.height,
      src: photo.url("w1080") || photo.url("w640") || photo.url("w320"),
      srcset: photo.srcset,
      placeholder: photo.placeholder,
      color: photo.dominant_color,
      alt: alt_for(post, photo, index),
      focal_x: photo.focal_x,
      focal_y: photo.focal_y
    }
  end

  # Every photo says something to someone who can't see it: the creator's
  # words, or until those arrive, which photo of whose post it is.
  def alt_for(post, photo, index)
    return photo.alt_text.presence || "Video by @#{post.profile.handle}" if photo.video?

    photo.alt_text.presence ||
      "Photo #{index + 1} of #{[ post.photos_count, 1 ].max} by @#{post.profile.handle}"
  end

  def author(profile)
    avatar = profile.user.avatar
    {
      handle: profile.handle,
      display_name: profile.display_name.presence || profile.handle,
      avatar_url: avatar.present? ? avatar.url : nil,
      verified: profile.verified_badge?,
      official_organization: profile.official_brand&.name
    }
  end

  # Views, link clicks, supporters and money, per post, in three queries for a
  # whole page of posts.
  def stats_for(posts)
    ids = posts.map(&:id)
    return {} if ids.empty?

    totals = PostDailyStat.where(post_id: ids).group(:post_id)
      .pluck(:post_id, Arel.sql("SUM(views)"), Arel.sql("SUM(unique_viewers)"), Arel.sql("SUM(video_plays)"), Arel.sql("SUM(video_completions)"))
      .index_by(&:first)
    paid = Support.paid.where(post_id: ids)
    supporters = paid.group(:post_id).count
    revenue = paid.group(:post_id).sum(:amount_cents)
    posts.to_h do |post|
      _, views, uniques, plays, completions = totals[post.id]
      stats = {
        views: views.to_i,
        unique_viewers: uniques.to_i,
        clicks: post.link&.clicks_count.to_i,
        supporters: supporters[post.id].to_i,
        revenue_cents: revenue[post.id].to_i,
        likes: post.likes_count,
        comments: post.comments_count,
        saves: post.saves_count
      }
      if plays.to_i.positive? || post.photos.first&.video?
        stats.merge!(video_plays: plays.to_i, video_completions: completions.to_i)
      end
      [ post.id, stats ]
    end
  end

  def empty_stats = { views: 0, unique_viewers: 0, clicks: 0, supporters: 0, revenue_cents: 0, likes: 0, comments: 0, saves: 0 }
end
