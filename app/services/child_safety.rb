# Production creator photos only. A configured bucket also serves other
# products, so it is deliberately NOT the switch for accepting new photos.
module ChildSafety
  class Unavailable < StandardError; end
  Signal = Data.define(:kind, :reference)
  REKOGNITION_ONLY_MODES = %w[founder_rekognition creators_rekognition].freeze
  HIVE_PILOT_MODES = %w[hybrid founder].freeze
  HIVE_MODES = (HIVE_PILOT_MODES + %w[hive_combined]).freeze
  AUTO_PILOT_MODES = (HIVE_PILOT_MODES + REKOGNITION_ONLY_MODES).freeze
  PILOT_MODES = (AUTO_PILOT_MODES + %w[manual_review]).freeze
  ADMIN_ID = /\A[1-9]\d{0,17}\z/

  module_function

  def pilot_mode
    provider = ENV["CHILD_SAFETY_PROVIDER"]
    provider if Rails.env.production? && PILOT_MODES.include?(provider)
  end

  def manual_review?
    pilot_mode == "manual_review"
  end

  def founder_pilot?
    %w[founder founder_rekognition].include?(pilot_mode)
  end

  def all_creators? = pilot_mode == "creators_rekognition"

  # Never infer the uploader from the order or size of the responder list.
  def founder_id
    id = ENV["CHILD_SAFETY_FOUNDER_ID"].to_s.strip
    id.to_i if ADMIN_ID.match?(id)
  end

  def responder_ids
    ids = ENV["CHILD_SAFETY_ADMIN_IDS"].to_s.split(",", -1).map(&:strip)
    return [] unless ids.all? { |id| ADMIN_ID.match?(id) }

    ids.map(&:to_i).uniq
  end

  def contact
    address = ENV["CHILD_SAFETY_EMAIL"].to_s.strip
    if address.empty? && founder_pilot? && responder_ids.include?(founder_id)
      address = User.where(id: founder_id, role: "admin").where.not(email_verified_at: nil).pick(:email)
    end
    address if URI::MailTo::EMAIL_REGEXP.match?(address)
  end

  def verified_responders
    User.where(role: "admin", id: responder_ids).where.not(email_verified_at: nil)
  end

  # A shared pager may itself include the subject. For responder conflicts
  # page another named responder directly, never the default mailbox.
  def contact_for(subject_id)
    raise Unavailable, "Unknown report subject" unless subject_id

    address = contact
    email, role = User.where(id: subject_id).pick(:email, :role)
    if email && role != "admin" && !responder_ids.include?(subject_id) && !email.casecmp?(address.to_s)
      return address
    end

    alternate = verified_responders.where.not(id: subject_id).order(:id).pluck(:email).find do |candidate|
      URI::MailTo::EMAIL_REGEXP.match?(candidate) && !candidate.casecmp?(email.to_s)
    end
    raise Unavailable, "Independent safety responder unavailable" unless alternate

    alternate
  end

  # Names only: safe to print in an operator preflight, never in the API.
  def blockers
    missing = []
    missing << "MEDIA_BUCKET" if ENV["MEDIA_BUCKET"].blank?
    missing << "MEDIA_MODERATION" unless [ nil, "rekognition" ].include?(ENV["MEDIA_MODERATION"].presence)
    if HIVE_MODES.include?(ENV["CHILD_SAFETY_PROVIDER"])
      missing << "HIVE_CSA_PROJECT_ID" unless ENV["HIVE_CSA_PROJECT_ID"].to_s.match?(/\A[\w-]+\z/)
      missing << "HIVE_CSA_API_KEY" if ENV["HIVE_CSA_API_KEY"].blank?
    elsif !PILOT_MODES.include?(ENV["CHILD_SAFETY_PROVIDER"])
      missing << "CHILD_SAFETY_PROVIDER"
    end
    missing << "MEDIA_REGION" if PILOT_MODES.include?(ENV["CHILD_SAFETY_PROVIDER"]) && ENV["MEDIA_REGION"] != "us-east-1"
    missing << "CHILD_SAFETY_EMAIL" unless contact
    ids = responder_ids
    missing << "CHILD_SAFETY_FOUNDER_ID" if founder_pilot? && !ids.include?(founder_id)
    missing << "CHILD_SAFETY_ADMIN_IDS" unless ids.size >= 2 && User.where(role: "admin", id: ids).count == ids.size
    if (all_creators? || founder_pilot?) && verified_responders.count < 2
      missing << "two independent responders with confirmed alert addresses"
    end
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
    return :manual_review if manual_review?
    # An explicit pilot policy, never a fallback for an unavailable Hive check.
    return :not_run if REKOGNITION_ONLY_MODES.include?(pilot_mode)
    raise Unavailable, "Unknown photo check" unless HIVE_MODES.include?(ENV["CHILD_SAFETY_PROVIDER"])

    HiveCombined.new.check(path)
  end
end
