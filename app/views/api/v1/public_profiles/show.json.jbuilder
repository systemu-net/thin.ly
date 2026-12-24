if @private
  # Placeholder for a private profile — minimal branded identity only.
  json.handle @profile.handle
  json.display_name @profile.display_name
  json.accent @profile.accent
  json.is_owner @is_owner
  json.private true
  json.support nil
else
  json.partial! "api/v1/profiles/profile_core", profile: @profile
  json.is_owner @is_owner
  # Which photo is the cover, and whether visitors see it yet: for the owner only.
  json.merge! @profile.cover_owner_json if @is_owner
  json.photo_uploads_enabled MediaStorage.photo_uploads_enabled?(current_user) if @is_owner
  json.video_uploads_enabled MediaStorage.video_uploads_enabled?(current_user) if @is_owner
  json.private false
  # Whether visitors can see it (false only ever reaches the page's owner).
  json.is_public @profile.is_public?

  # Follower count is gated by the owner's show_followers privacy flag; the
  # owner always sees theirs, and the switch (phase 4).
  json.followers_count(@profile.show_followers? || @is_owner ? @profile.followers_count : nil)
  json.show_followers @profile.show_followers? if @is_owner
  json.show_photo_history @profile.show_photo_history? if @is_owner
  # The owner's hidden words and what they're holding; never anyone else's to see.
  if @is_owner
    json.hidden_words @profile.hidden_words
    json.hide_offensive_comments @profile.hide_offensive_comments?
    json.held_comments_count PostComments.held_count(@profile)
  end
  # What this signed-in visitor has done here (phase 4).
  json.viewer({ following: @following }) if current_user && !@is_owner

  json.links @profile_links do |profile_link|
    json.partial! "api/v1/profiles/link", profile_link: profile_link, spark: @spark[profile_link.link_id]
  end

  # thin.ly Support — what a visitor may see and pay for here, or null.
  json.support @support
  json.shop @shop
  json.exclusives_count @exclusives_count if @exclusives_count

  # Creator pages, phase 3: memberships, when switched on for this creator.
  # `members_live`: visitors can join right now (the creator's Stripe account
  # takes payments).
  json.members_enabled !@tiers.nil?
  if @tiers
    json.members_live @members_live
    json.tiers @tiers do |tier|
      json.call(tier, :id, :name, :price_cents, :currency, :interval, :benefits, :monthly_cents)
    end
    json.membership(@membership && {
      id: @membership.id, label: @membership.label, tier_id: @membership.tier_id, status: @membership.status,
      cancel_at_period_end: @membership.cancel_at_period_end, current_period_end: @membership.current_period_end&.iso8601
    })
  end

  # Creator pages, phase 2: posts, when switched on for this creator.
  json.posts_enabled @grid.present?
  if @grid
    json.posts_count @posts_count
    json.grid @grid
    json.highlights @highlights
  end
end
