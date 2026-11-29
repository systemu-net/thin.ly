# What a shared link to a creator's page shows in iMessage, WhatsApp, X,
# LinkedIn and Slack, and what search engines read (CREATOR_PAGES.md, phase 1).
#
# The app is one HTML shell for every page (app/views/static/ui.html, rebuilt
# from the front end by CI), so before this every `/@handle` was shared as
# "thin.ly — Short links…". StaticController#ui now asks PageMeta for the
# page's own title, description, photo and JSON-LD and writes them into the
# shell's <head>. Every visitor gets the same HTML; nothing depends on who asks.
module PageMeta
  PROFILE_PATH = %r{\A/@([a-z0-9_.\-]+)/?\z}i
  POST_PATH = %r{\A/@([a-z0-9_.\-]+)/p/([A-Za-z0-9]{1,40})/?\z}i
  # A post opened from a #tag's page (/tags/animation/@maria/p/<code>):
  # previewed as the post, pointing at its own address.
  TAG_POST_PATH = %r{\A/tags/[^/]+/@([a-z0-9_.\-]+)/p/([A-Za-z0-9]{1,40})/?\z}i
  SITE = "thin.ly".freeze

  module_function

  # => a meta hash for this path, or nil to leave the shell as it is.
  def for_path(path)
    if (match = path.to_s.match(POST_PATH) || path.to_s.match(TAG_POST_PATH))
      return for_post(match[1], match[2])
    end

    handle = path.to_s[PROFILE_PATH, 1]
    return nil unless handle

    profile = Profile.includes(:user, :support_page).find_by_handle(handle)
    return missing(handle) unless profile
    return private_profile(profile) unless profile.is_public?

    public_profile(profile)
  end

  # A shared post shows its first photo, large, with the creator's name and
  # the caption (CREATOR_PAGES.md §1: "a post shared to WhatsApp shows its photo").
  def for_post(handle, code)
    profile = Profile.includes(:user).find_by_handle(handle)
    return missing(handle) unless profile
    return private_profile(profile) unless profile.is_public?

    post = PublicPosts.visible?(profile) ? PublicPosts.find(profile, code) : nil
    return missing_post(profile, code) unless post

    post_meta(profile, post)
  end

  def post_meta(profile, post)
    return members_post_meta(profile, post) if post.members_only?

    name = profile.display_name.presence || profile.handle
    url = "#{origin}/@#{profile.handle}/p/#{post.code}"
    photo = post.photos.first
    variant = photo && (photo.variants["w1080"] || photo.variants["w640"])
    # A JPEG made from the photo when a crawler asks (PublicPostsController
    # #share_image): not every app promises to show WebP. The photo's id in
    # the address means a new first photo is a new preview.
    image = variant && "#{origin}/api/v1/profiles/#{profile.handle}/posts/#{post.code}/share.jpg?v=#{photo.id}"
    words = post.caption.to_s.squish.presence
    {
      title: words ? "#{name} on #{SITE}: “#{words.truncate(70)}”" : "A post by #{name} (@#{profile.handle}) · #{SITE}",
      description: (words || "#{name} on #{SITE}.").truncate(200),
      url: url,
      image: image,
      image_alt: photo && PostPresenter.alt_for(post, photo, 0),
      image_width: variant && variant["width"],
      image_height: variant && variant["height"],
      type: "article",
      card: image ? "summary_large_image" : "summary",
      robots: "index, follow",
      json_ld: {
        "@context" => "https://schema.org",
        "@type" => "SocialMediaPosting",
        "url" => url,
        "datePublished" => post.published_at&.iso8601,
        "headline" => words&.truncate(110),
        "articleBody" => words,
        "image" => image && { "@type" => "ImageObject", "url" => image, "width" => variant&.dig("width"),
                              "height" => variant&.dig("height"), "caption" => PostPresenter.alt_for(post, photo, 0) }.compact,
        "author" => { "@type" => "Person", "name" => name, "alternateName" => "@#{profile.handle}",
                      "url" => "#{origin}/@#{profile.handle}" }
      }.compact
    }
  end

  # A members-only post shares no photo and no caption: only whose it is.
  def members_post_meta(profile, post)
    name = profile.display_name.presence || profile.handle
    {
      title: "A members-only post by #{name} (@#{profile.handle}) · #{SITE}",
      description: "For #{name}'s members on thin.ly.",
      url: "#{origin}/@#{profile.handle}/p/#{post.code}",
      type: "website", card: "summary", robots: "noindex, follow"
    }
  end

  def missing_post(profile, code)
    {
      title: "@#{profile.handle} · #{SITE}",
      description: "This post isn't here anymore.",
      url: "#{origin}/@#{profile.handle}/p/#{code}",
      type: "website", card: "summary", robots: "noindex, nofollow"
    }
  end

  def public_profile(profile)
    name = profile.display_name.presence || profile.handle
    url = "#{origin}/@#{profile.handle}"
    image = avatar_url(profile)
    description = profile.bio.to_s.squish.presence ||
                  (SupportPayments.live_page(profile) ? "Support #{name} on thin.ly." : "#{name} on thin.ly.")
    {
      title: "#{name} (@#{profile.handle}) · #{SITE}",
      description: description.truncate(200),
      url: url,
      image: image,
      image_alt: image && "Photo of #{name}",
      type: "profile",
      card: "summary",
      robots: "index, follow",
      json_ld: {
        "@context" => "https://schema.org",
        "@type" => "ProfilePage",
        "url" => url,
        "mainEntity" => {
          "@type" => "Person",
          "name" => name,
          "alternateName" => "@#{profile.handle}",
          "description" => profile.bio.to_s.squish.presence,
          "image" => image,
          "url" => url,
          "sameAs" => social_urls(profile).presence
        }.compact
      }
    }
  end

  # The handle is all a private page gives away.
  def private_profile(profile)
    {
      title: "@#{profile.handle} · #{SITE}",
      description: "This page is private.",
      url: "#{origin}/@#{profile.handle}",
      type: "website", card: "summary", robots: "noindex, nofollow"
    }
  end

  def missing(handle)
    {
      title: "@#{handle} · #{SITE}",
      description: "There's no page here yet.",
      url: "#{origin}/@#{handle.downcase}",
      type: "website", card: "summary", robots: "noindex, nofollow"
    }
  end

  # Rewrites the shell's <head>: replaces the tags it already has, adds the
  # ones it lacks. Byte-for-byte the same everywhere else.
  def inject(html, meta)
    return html if meta.nil?

    head_end = html.index("</head>")
    return html unless head_end

    head = html[0...head_end]
    head = replace_title(head, meta[:title])
    added = []
    {
      [ "name", "description" ] => meta[:description],
      [ "name", "robots" ] => meta[:robots],
      [ "property", "og:type" ] => meta[:type],
      [ "property", "og:title" ] => meta[:title],
      [ "property", "og:description" ] => meta[:description],
      [ "property", "og:url" ] => meta[:url],
      [ "property", "og:image" ] => meta[:image],
      [ "property", "og:image:alt" ] => meta[:image_alt],
      [ "property", "og:image:width" ] => meta[:image_width],
      [ "property", "og:image:height" ] => meta[:image_height],
      [ "name", "twitter:card" ] => meta[:card],
      [ "name", "twitter:title" ] => meta[:title],
      [ "name", "twitter:description" ] => meta[:description],
      [ "name", "twitter:image" ] => meta[:image]
    }.each do |(attribute, key), value|
      head, missing = set_meta(head, attribute, key, value)
      added << missing if missing
    end
    head, canonical = set_canonical(head, meta[:url])
    added << canonical if canonical
    added << json_ld_tag(meta[:json_ld]) if meta[:json_ld]

    head + added.map { |tag| "  #{tag}\n" }.join + html[head_end..]
  end

  def replace_title(head, title)
    return head if title.blank?

    head.sub(%r{<title>.*?</title>}m) { "<title>#{escape(title)}</title>" }
  end

  # => [ head, tag to add or nil ]. A nil value removes the tag, so a page
  # never inherits the shell's generic image or description by accident.
  def set_meta(head, attribute, key, value)
    pattern = %r{<meta\s+#{attribute}="#{Regexp.escape(key)}"\s+content="[^"]*"\s*/?>\n?}
    tag = value.present? ? %(<meta #{attribute}="#{key}" content="#{escape(value)}" />) : nil
    if head.match?(pattern)
      [ head.sub(pattern) { tag ? "#{tag}\n" : "" }, nil ]
    else
      [ head, tag ]
    end
  end

  def set_canonical(head, url)
    return [ head, nil ] if url.blank?

    pattern = %r{<link\s+rel="canonical"\s+href="[^"]*"\s*/?>}
    tag = %(<link rel="canonical" href="#{escape(url)}" />)
    head.match?(pattern) ? [ head.sub(pattern) { tag }, nil ] : [ head, tag ]
  end

  # JSON inside a <script> must not be able to close it.
  def json_ld_tag(data)
    json = data.to_json.gsub("<", "\\u003c").gsub(">", "\\u003e").gsub("&", "\\u0026")
    %(<script type="application/ld+json">#{json}</script>)
  end

  def escape(value) = ERB::Util.html_escape(value.to_s)

  def origin = SalesMessages.app_origin

  # Only a photo link previews can show: avatars are stored as WebP.
  def avatar_url(profile)
    avatar = profile.user&.avatar
    return nil unless avatar.present?

    url = avatar.url.to_s
    url.start_with?("http") ? url : nil
  end

  def social_urls(profile)
    profile.socials.to_h.values.filter_map do |value|
      value = value.to_s.strip
      value if value.match?(%r{\Ahttps?://\S+\z}i)
    end
  end
end
