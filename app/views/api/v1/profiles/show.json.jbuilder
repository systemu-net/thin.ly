# Owner view of their own profile — full, including private/owner-only fields.
json.partial! "api/v1/profiles/profile_core", profile: @profile

json.is_owner true
json.photo_uploads_enabled MediaStorage.photo_uploads_enabled?(current_user)
json.video_uploads_enabled MediaStorage.video_uploads_enabled?(current_user)
json.merge! @profile.cover_owner_json

json.privacy do
  Profile::PRIVACY_KEYS.each { |flag| json.set! flag, @profile.public_send("#{flag}?") }
end

json.published_at @profile.published_at
json.followers_count @profile.followers_count
json.following_count @profile.following_count
# Phase 4: the words that hold comments for review, and how many are waiting.
json.hidden_words @profile.hidden_words
json.hide_offensive_comments @profile.hide_offensive_comments?
json.held_comments_count PostComments.held_count(@profile)
