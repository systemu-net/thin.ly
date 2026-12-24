# Turns what the composer or the posts manager sends into a post
# (CREATOR_PAGES.md §2). Only the creator's own photos can be attached, and
# only ones not already in another post; no id from the client can reach
# anyone else's.
#
#   PostComposer.new(post, user: user).call(caption: "…", photo_ids: [3, 1], status: "published")
#
# `status` is where the post should end up: draft, scheduled (with
# scheduled_at), published or archived. `pinned` pins or unpins. Scheduling
# keeps to the plan's cap on posts waiting to go out (PlanEntitlements).
class PostComposer
  class Invalid < StandardError
    attr_reader :errors

    def initialize(errors)
      @errors = Array(errors).compact_blank
      super(@errors.first || "That didn't work.")
    end
  end

  # comments_mode (phase 4) is checked by Post's own validation.
  FIELDS = %w[caption aspect ask_for_support show_support_count comments_mode].freeze

  def initialize(post, user:)
    @post = post
    @user = user
  end

  def call(params)
    params = params.to_h.with_indifferent_access
    Post.transaction do
      assign_fields(params)
      assign_audience(params) if params.key?(:audience) || params.key?(:min_tier_id)
      post.public_preview = params[:public_preview].to_s.squish.presence if params.key?(:public_preview)
      post.public_preview = nil unless post.members_only?
      post.save!
      assign_photos(params[:photo_ids], params[:alt_texts]) if params.key?(:photo_ids)
      assign_alt_texts(params[:alt_texts]) if params.key?(:alt_texts) && !params.key?(:photo_ids)
      move_to(params[:status].to_s, params[:scheduled_at]) if params[:status].present?
      check_content!
      pin(params[:pinned]) if params.key?(:pinned)
    end
    # After the transaction: moving files can't be rolled back, so it runs
    # once the post is saved as it should be.
    post.photos.reset
    post.place_photos!
    post.photos.reset
    post
  rescue ActiveRecord::RecordInvalid => e
    raise Invalid, e.record.errors.full_messages
  rescue ArgumentError => e
    raise Invalid, e.message
  end

  private

  attr_reader :post, :user

  def assign_fields(params)
    FIELDS.each do |field|
      next unless params.key?(field)

      value = params[field]
      post[field] = field == "caption" ? value.to_s.gsub(/[[:cntrl:]&&[^\n]]/, " ").strip.presence : value
    end
  end

  # Everyone, or members (phase 3): any member, or a tier and those worth as
  # much. Only the creator's own tiers, and only with memberships switched on.
  def assign_audience(params)
    audience = params.key?(:audience) ? params[:audience].to_s : post.audience
    raise ArgumentError, "Choose who can see it." unless Post::AUDIENCES.include?(audience)
    raise ArgumentError, "Memberships aren't switched on for your page yet." if audience == "members" && !post.profile.members_enabled?

    post.audience = audience
    tier_id = params[:min_tier_id].presence
    post.min_tier = audience == "members" && tier_id ? post.profile.membership_tiers.find_by(id: tier_id) : nil
    raise ArgumentError, "That tier isn't one of yours." if audience == "members" && tier_id && post.min_tier.nil?
  end

  # The photos, in this order. Photos dropped from a post are deleted with
  # their files; the creator removed them.
  def assign_photos(ids, alt_texts)
    ids = Array(ids).map(&:to_i).uniq
    raise ArgumentError, "A post can have up to #{Post::MAX_PHOTOS} photos." if ids.size > Post::MAX_PHOTOS

    found = user.media_assets.where(id: ids).where(post_id: [ nil, post.id ]).index_by(&:id)
    missing = ids - found.keys
    raise ArgumentError, "One of those photos isn't yours to use, or is in another post." if missing.any?
    if found.values.any?(&:video?)
      raise ArgumentError, "A video must be the only attachment." if ids.size != 1
      raise ArgumentError, "Video uploads are unavailable." if !found.values.first.post_id? && !MediaStorage.video_uploads_enabled?(user)
    end
    if found.values.any? { |asset| !asset.post_id? } && !MediaStorage.photo_uploads_enabled?(user)
      raise ArgumentError, "Photo uploads are unavailable for this account."
    end

    usable = found.values.reject { |asset| asset.status.in?(%w[uploading failed]) }
    raise ArgumentError, "A photo hasn't finished uploading, or couldn't be used." if usable.size != found.size

    texts = alt_texts.respond_to?(:to_unsafe_h) ? alt_texts.to_unsafe_h : alt_texts.to_h
    post.photos.where.not(id: ids).find_each(&:destroy!)
    ids.each_with_index do |id, index|
      asset = found[id]
      asset.post = post
      asset.position = index
      asset.alt_text = clean_alt(texts[id.to_s]) if texts.key?(id.to_s)
      asset.save!
    end
    post.update_columns(photos_count: ids.size)
    post.photos.reset
  end

  def assign_alt_texts(alt_texts)
    texts = alt_texts.respond_to?(:to_unsafe_h) ? alt_texts.to_unsafe_h : alt_texts.to_h
    post.photos.where(id: texts.keys.map(&:to_i)).find_each do |photo|
      photo.update!(alt_text: clean_alt(texts[photo.id.to_s]))
    end
    post.photos.reset
  end

  def clean_alt(text)
    text.to_s.gsub(/[[:cntrl:]]/, " ").squish.first(MediaAsset::ALT_TEXT_LIMIT).presence
  end

  def move_to(target, scheduled_at)
    case target
    when "published"
      if post.archived? then post.restore!
      elsif !post.published? then post.publish!
      end
    when "scheduled"
      raise ArgumentError, "This post is already out. Archive it instead." if post.published? || post.archived?
      # The plan's cap on posts waiting to go out (Free: 10). Moving one that's
      # already waiting to another time takes no new place.
      if !post.scheduled? && !PlanEntitlements.allowed?(user, :scheduled_posts)
        raise ArgumentError, PlanEntitlements.scheduling_limit_message(user)
      end

      post.schedule!(parse_time(scheduled_at))
    when "draft"
      raise ArgumentError, "This post is already out. Archive it to take it down." if post.published? || post.archived?

      post.unschedule! if post.scheduled?
    when "archived"
      raise ArgumentError, "Only a published post can be archived." unless post.published? || post.archived?

      post.archive! if post.published?
    else
      raise ArgumentError, "Unknown status: #{target}"
    end
  end

  def parse_time(value)
    time = value.present? ? Time.zone.parse(value.to_s) : nil
    raise ArgumentError, "Pick a date and time to post it." unless time

    time
  rescue ArgumentError, TypeError
    raise ArgumentError, "Pick a date and time to post it."
  end

  # Edits without a status transition still need the final text and photo set checked.
  def check_content!
    return unless post.published? || post.scheduled?

    problem = post.content_problem(post.photos.reload.to_a)
    raise ArgumentError, problem if problem
  end

  def pin(value)
    ActiveModel::Type::Boolean.new.cast(value) ? (post.pinned? || post.pin!) : (post.pinned? && post.unpin!)
  end
end
