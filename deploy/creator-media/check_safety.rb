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
if (mode = ChildSafety.pilot_mode)
  grants = Profile.where("features @> ?", [ "photo_uploads" ].to_json)
  pending = MediaAsset.where(status: "held").where("moderation->>'review_mode' = ?", mode)
  if ChildSafety.founder_pilot?
    grants = grants.where(user_id: ChildSafety.founder_id)
    reviewers = User.where(role: "admin", id: ChildSafety.responder_ids).where.not(id: ChildSafety.founder_id)
    puts "Independent reviewers: #{reviewers.count} (flagged photos stay blocked until independently reviewed)"
    puts "Alert destination: #{ENV['CHILD_SAFETY_EMAIL'].present? ? 'configured pager' : 'founder account (verification required)'}"
  end
  puts "#{mode}: #{grants.count} upload grants, #{pending.count} waiting for review"
  puts "Pilot switch: #{ENV['MEDIA_UPLOADS_ENABLED'] == 'true' ? 'on' : 'off'}"
  if ARGV.first.present? || ChildSafety.founder_pilot?
    user = ARGV.first.present? ? Profile.find_by_handle(ARGV.first)&.user : User.find_by(id: ChildSafety.founder_id)
    profile = MediaStorage.pilot_profile(user)
    missing << "eligible pilot creator" unless profile
    puts "Selected creator intake: #{MediaStorage.photo_uploads_enabled?(user) ? 'enabled' : 'disabled'}"
    automatic = ChildSafety::AUTO_PILOT_MODES.include?(mode) && profile&.feature?(:photo_auto_approval)
    missing << "founder photo_auto_approval grant" if ChildSafety.founder_pilot? && !automatic
    policy = if !automatic
      "manual review"
    elsif mode == ChildSafety::REKOGNITION_ONLY
      "auto-approve after Rekognition passes (no Hive matching)"
    else
      "auto-approve after both checks pass"
    end
    puts "Selected creator policy: #{policy}" if profile
  end
elsif ARGV.first.present?
  missing << "pilot mode for creator-specific check"
end
pending = MediaAsset.where(status: %w[uploaded processing held]).where("moderation->>'review_mode' IS DISTINCT FROM ?", ChildSafety.pilot_mode)
missing << "pending photos from another mode (#{pending.count})" if pending.exists?
puts "Global creator flags: #{Profile.features_for_everyone.join(', ').presence || 'none'}"
abort "NOT READY: #{missing.join(', ')}" if missing.any?

puts "Configuration present. This does NOT verify access, provider behavior, paging, legal approval or evidence retention. Complete the runbook before rollout."
