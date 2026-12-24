# == Schema Information
#
# Table name: reports
#
#  id                   :bigint           not null, primary key
#  details              :text
#  reason               :string           not null
#  reporter_fingerprint :string
#  resolution_note      :text
#  resolved_at          :datetime
#  status               :string           default("open"), not null
#  subject_type         :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  reporter_id          :bigint
#  resolved_by_id       :bigint
#  subject_id           :bigint           not null
#  subject_user_id      :bigint
#
# Indexes
#
#  index_reports_on_reporter_id            (reporter_id)
#  index_reports_on_resolved_by_id         (resolved_by_id)
#  index_reports_on_status_and_created_at  (status,created_at)
#  index_reports_on_subject                (subject_type,subject_id)
#
# Foreign Keys
#
#  fk_rails_...  (reporter_id => users.id) ON DELETE => nullify
#  fk_rails_...  (resolved_by_id => users.id) ON DELETE => nullify
#
class Report < ApplicationRecord
  REASONS = %w[spam scam harassment hate violence sexual child_safety self_harm impersonation copyright other].freeze
  URGENT_REASONS = %w[child_safety self_harm violence].freeze
  STATUSES = %w[open actioned dismissed].freeze
  SUBJECT_TYPES = %w[Profile Comment Post].freeze

  belongs_to :reporter, class_name: "User", optional: true, inverse_of: :reports_made
  # Keep a report resolvable even when the author deleted its subject.
  belongs_to :subject, polymorphic: true, optional: true
  belongs_to :resolved_by, class_name: "User", optional: true

  before_validation(on: :create) { self.subject_user_id = subject&.user_id }
  validates :subject_user_id, presence: true, on: :create

  validates :reason, inclusion: { in: REASONS }
  validates :status, inclusion: { in: STATUSES }
  validates :subject_type, inclusion: { in: SUBJECT_TYPES }
  validates :subject, presence: true, on: :create
  validates :details, length: { maximum: 2000 }
  validates :resolution_note, length: { maximum: 2000 }

  scope :unresolved, -> { where(status: "open") }
  # SQL != also excludes legacy reports where the author could not be recovered.
  scope :independent_of, ->(user) { where.not(subject_user_id: user.id) }

  after_create_commit :alert_admins, if: -> { urgent? || ChildSafety.launch_conflict?(subject_user_id) }

  def self.fingerprint(ip)
    return nil if ip.blank?

    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "report:#{ip}").first(24)
  end

  def urgent? = URGENT_REASONS.include?(reason)

  def resolve!(by:, status:, note: nil)
    raise ActiveRecord::RecordNotFound if subject_user_id.nil? || subject_user_id == by.id

    update!(status: status, resolved_by: by, resolved_at: Time.current, resolution_note: note.to_s.strip.presence)
  end

  private

  def alert_admins
    # Keep reviewer reports open and restricted until a safe route exists.
    # The mailer rechecks the recipient at delivery time for queued alerts.
    return if ChildSafety.launch_conflict?(subject_user_id) && !ChildSafety.launch_escalation

    ReportMailer.with(report_id: id).urgent.deliver_later
  end
end
