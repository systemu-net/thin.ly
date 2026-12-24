json.user do
  json.call(
    current_user, :id, :email, :created_at, :updated_at, :jti
  )
  json.avatar_url current_user.avatar.url if current_user.avatar.present?
  json.handle current_user.profile&.handle
  json.name current_user.profile&.display_name
  json.role current_user.role
  # "fan" accounts see their own corner, not the link tools (CREATOR_PAGES.md).
  json.onboarding current_user.onboarding
  # Creator pages, phase 2: posts are switched on per creator first.
  json.posts_enabled(current_user.onboarding != "fan" && current_user.profile&.posts_enabled? || false)
  json.photo_uploads_enabled MediaStorage.photo_uploads_enabled?(current_user)
  json.video_uploads_enabled MediaStorage.video_uploads_enabled?(current_user)
  # Phase 3: memberships, switched on per creator the same way.
  json.members_enabled(current_user.onboarding != "fan" && current_user.profile&.members_enabled? || false)
  # Landing pages aren't sold any more (2026-11-28); the menu shows them only
  # to accounts that already have one, and those keep working.
  json.has_landing_pages current_user.brand_pages.exists?
  json.plan do
    json.name current_user.plan.name
    json.features @features
  end
end
