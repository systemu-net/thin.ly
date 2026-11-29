# == Schema Information
#
# Table name: notifications
#
#  id           :bigint           not null, primary key
#  data         :jsonb            not null
#  emailed_at   :datetime
#  kind         :string           not null
#  read_at      :datetime
#  subject_type :string
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  actor_id     :bigint
#  recipient_id :bigint           not null
#  subject_id   :bigint
#
# Indexes
#
#  index_notifications_on_actor_id                     (actor_id)
#  index_notifications_on_recipient_id_and_created_at  (recipient_id,created_at)
#  index_notifications_on_recipient_id_and_read_at     (recipient_id,read_at)
#  index_notifications_once_per_subject                (recipient_id,kind,subject_type,subject_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id) ON DELETE => nullify
#  fk_rails_...  (recipient_id => users.id) ON DELETE => cascade
#
class Notification < ApplicationRecord
  KINDS = (%w[support.received post.not_published member.joined] + SocialNotices::KINDS).freeze

  belongs_to :recipient, class_name: "User", inverse_of: :notifications
  belongs_to :actor, class_name: "User", optional: true
  belongs_to :subject, polymorphic: true, optional: true

  validates :kind, inclusion: { in: KINDS }

  scope :unread, -> { where(read_at: nil) }
  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  def self.deliver!(recipient:, kind:, subject: nil, actor: nil, data: {})
    create!(recipient: recipient, kind: kind, subject: subject, actor: actor, data: data)
  rescue ActiveRecord::RecordNotUnique
    find_by!(recipient: recipient, kind: kind, subject: subject)
  end

  def read? = read_at.present?
end
