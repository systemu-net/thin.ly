# Read-only local configuration check. Does not send files, mail or reports.
abort "Run on the production worker." unless Rails.env.production?
abort "Apply the media safety migration first." unless MediaSafetyCase.table_exists?

missing = ChildSafety.blockers
missing << "Rekognition" unless MediaModeration.current.is_a?(MediaModeration::Rekognition)
puts "Rekognition attempts this UTC month: #{RekognitionUsage.used} / #{RekognitionUsage.attempt_limit}"
missing << "REKOGNITION_MONTHLY_BUDGET_USD invalid, zero or exhausted" unless RekognitionUsage.available?
recovery = Sidekiq::Cron::Job.find("media_safety_recovery")
unless recovery&.enabled? && recovery.klass == "MediaSafetyRecoveryJob" && recovery.cron == "*/2 * * * *"
  missing << "media_safety_recovery schedule"
end
missing << "outstanding media cases" if MediaSafetyCase.incomplete.exists?
missing << "unattributed open reports (restricted triage required)" if Report.unresolved.exists?(subject_user_id: nil)
global = ChildSafety.grant_free? || !ChildSafety.pilot_mode
puts "Global photo intake: #{global && MediaStorage.photo_intake_open? ? 'enabled' : 'disabled'}"
if (mode = ChildSafety.pilot_mode)
  pending = MediaAsset.where(status: "held").where("moderation->>'review_mode' = ?", mode)
  if ChildSafety.grant_free?
    missing << "CREATOR_FEATURES must include posts for everyone" unless Profile.features_for_everyone.include?("posts")
    audience = "all creators with posts"
    if ChildSafety.creator_launch?
      audience += " except the sole reviewer (ID #{ChildSafety.launch_reviewer_id || 'invalid'})"
      if ChildSafety.launch_escalation
        puts "Optional independent escalation: configured, verify delivery"
      else
        puts "WARNING: No safe independent contact. Reports about the reviewer stay open and restricted without email."
      end
      if ChildSafety.launch_reviewer_id
        stranded = MediaAsset.where(status: %w[uploaded processing held]).where("moderation->>'review_mode' = ?", mode)
          .where("moderation->>'launch_reviewer_id' IS DISTINCT FROM ? OR user_id = ?", ChildSafety.launch_reviewer_id.to_s, ChildSafety.launch_reviewer_id)
        missing << "pending launch photos without an eligible reviewer" if stranded.exists?
      end
    end
    puts "#{mode}: #{audience}, no personal grants, #{pending.count} waiting for review"
    puts "Auto-approve after Rekognition passes (no Hive matching); flags require independent review"
    puts "Responders with confirmed alert addresses: #{ChildSafety.verified_responders.count}"
  else
    grants = Profile.where("features @> ?", [ "photo_uploads" ].to_json)
    if ChildSafety.founder_pilot?
      grants = grants.where(user_id: ChildSafety.founder_id)
      reviewers = ChildSafety.verified_responders.where.not(id: ChildSafety.founder_id)
      puts "Independent reviewers: #{reviewers.count} (founder reports go to another responder)"
    end
    puts "#{mode}: #{grants.count} upload grants, #{pending.count} waiting for review"
  end
  puts "Pilot switch: #{ENV['MEDIA_UPLOADS_ENABLED'] == 'true' ? 'on' : 'off'}"
  if ARGV.first.present? || ChildSafety.founder_pilot?
    user = ARGV.first.present? ? Profile.find_by_handle(ARGV.first)&.user : User.find_by(id: ChildSafety.founder_id)
    profile = MediaStorage.pilot_profile(user)
    if ChildSafety.creator_launch? && user && user.id == ChildSafety.launch_reviewer_id
      missing << "reviewer must not upload" if profile
      puts "Selected creator policy: reviewer, text posts only"
    elsif !profile
      missing << "eligible pilot creator"
    end
    puts "Selected creator intake: #{MediaStorage.photo_uploads_enabled?(user) ? 'enabled' : 'disabled'}"
    automatic = ChildSafety::AUTO_PILOT_MODES.include?(mode) && MediaStorage.auto_eligible?(user)
    missing << "founder photo_auto_approval grant" if ChildSafety.founder_pilot? && !automatic
    policy = if !automatic
      "manual review"
    elsif ChildSafety::REKOGNITION_ONLY_MODES.include?(mode)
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
