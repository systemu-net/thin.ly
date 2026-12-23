# Read-only local configuration check. Does not send files, mail or reports.
abort "Run on the production worker." unless Rails.env.production?
abort "Apply the media safety migration first." unless MediaSafetyCase.table_exists?

missing = ChildSafety.blockers
missing << "Rekognition" unless MediaModeration.current.is_a?(MediaModeration::Rekognition)
recovery = Sidekiq::Cron::Job.find("media_safety_recovery")
unless recovery&.enabled? && recovery.klass == "MediaSafetyRecoveryJob" && recovery.cron == "*/2 * * * *"
  missing << "media_safety_recovery schedule"
end
missing << "outstanding media cases" if MediaSafetyCase.incomplete.exists?
puts "Global photo intake: #{MediaStorage.photo_uploads_enabled? ? 'enabled' : 'disabled'}"
if ChildSafety.manual_review?
  grants = Profile.where("features @> ?", [ "photo_uploads" ].to_json).count
  pending = MediaAsset.where(status: "held").where("moderation->>'review_mode' = 'manual_review'")
  puts "Manual review: #{grants} grants, #{pending.count} waiting for review"
  puts "Pilot switch: #{ENV['MEDIA_UPLOADS_ENABLED'] == 'true' ? 'on' : 'off'}"
  if ARGV.first.present?
    user = Profile.find_by_handle(ARGV.first)&.user
    missing << "eligible pilot creator" unless MediaStorage.pilot_creator?(user)
    puts "Selected creator intake: #{MediaStorage.photo_uploads_enabled?(user) ? 'enabled' : 'disabled'}"
  end
elsif ARGV.first.present?
  missing << "manual_review mode for creator-specific check"
end
puts "Global creator flags: #{Profile.features_for_everyone.join(', ').presence || 'none'}"
abort "NOT READY: #{missing.join(', ')}" if missing.any?

puts "Configuration present. This does NOT verify access, provider behavior, paging, legal approval or evidence retention. Complete the runbook before rollout."
