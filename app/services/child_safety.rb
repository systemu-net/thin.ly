# Production creator photos only. A configured bucket also serves other
# products, so it is deliberately NOT the switch for accepting new photos.
module ChildSafety
  class Unavailable < StandardError; end

  module_function

  def responder_ids
    ids = ENV["CHILD_SAFETY_ADMIN_IDS"].to_s.split(",", -1).map(&:strip)
    return [] unless ids.all? { |id| id.match?(/\A[1-9]\d{0,17}\z/) }

    ids.map(&:to_i).uniq
  end

  def contact
    address = ENV["CHILD_SAFETY_EMAIL"].to_s.strip
    address if URI::MailTo::EMAIL_REGEXP.match?(address)
  end

  # Names only: safe to print in an operator preflight, never in the API.
  def blockers
    missing = []
    missing << "MEDIA_BUCKET" if ENV["MEDIA_BUCKET"].blank?
    missing << "MEDIA_MODERATION" unless [ nil, "rekognition" ].include?(ENV["MEDIA_MODERATION"].presence)
    missing << "CHILD_SAFETY_PROVIDER" unless ENV["CHILD_SAFETY_PROVIDER"] == "hive_combined"
    missing << "HIVE_CSA_PROJECT_ID" unless ENV["HIVE_CSA_PROJECT_ID"].to_s.match?(/\A[\w-]+\z/)
    missing << "HIVE_CSA_API_KEY" if ENV["HIVE_CSA_API_KEY"].blank?
    missing << "CHILD_SAFETY_EMAIL" unless contact
    ids = responder_ids
    missing << "CHILD_SAFETY_ADMIN_IDS" unless ids.size >= 2 && User.where(role: "admin", id: ids).count == ids.size
    bucket = ENV["CHILD_SAFETY_BUCKET"].to_s
    missing << "CHILD_SAFETY_BUCKET" unless bucket.match?(/\A[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\z/) &&
      ![ ENV["MEDIA_BUCKET"], ENV["S3_BUCKET"] ].include?(bucket)
    missing << "CHILD_SAFETY_KMS_KEY_ARN" unless ENV["CHILD_SAFETY_KMS_KEY_ARN"].to_s.match?(/\Aarn:aws:kms:us-east-1:\d{12}:key\/[\w-]+\z/)
    missing << "CHILD_SAFETY_RUNBOOK_APPROVED" unless ENV["CHILD_SAFETY_RUNBOOK_APPROVED"] == "true"
    missing << "overdue incident response" if MediaSafetyCase.overdue.exists?
    missing
  end

  def check(path)
    return :clear unless Rails.env.production?

    HiveCombined.new.check(path)
  end
end
