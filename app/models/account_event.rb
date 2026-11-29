# == Schema Information
#
# Table name: account_events
#
#  id              :bigint           not null, primary key
#  mrr_after_cents :integer          default(0), not null
#  mrr_delta_cents :integer          default(0), not null
#  name            :string           not null
#  occurred_at     :datetime         not null
#  properties      :jsonb            not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  user_id         :bigint
#
# Indexes
#
#  index_account_events_on_name_and_occurred_at     (name,occurred_at)
#  index_account_events_on_user_id                  (user_id)
#  index_account_events_on_user_id_and_occurred_at  (user_id,occurred_at)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id) ON DELETE => nullify
#
class AccountEvent < ApplicationRecord
  belongs_to :user, optional: true

  MRR_NEW = "mrr.new"
  MRR_EXPANSION = "mrr.expansion"
  MRR_CONTRACTION = "mrr.contraction"
  MRR_CHURN = "mrr.churn"
  MRR_REACTIVATION = "mrr.reactivation"
  # A pause offered instead of a cancellation: no revenue while paused, and not
  # a churn — the customer is still a customer and billing resumes by itself.
  MRR_PAUSED = "mrr.paused"
  MRR_RESUMED = "mrr.resumed"
  MRR_KINDS = [ MRR_NEW, MRR_EXPANSION, MRR_CONTRACTION, MRR_CHURN, MRR_REACTIVATION, MRR_PAUSED, MRR_RESUMED ].freeze

  validates :name, presence: true, length: { maximum: 80 }
  validates :occurred_at, presence: true

  scope :mrr, -> { where(name: MRR_KINDS) }
  scope :named, ->(name) { where(name: name) }
  scope :during, ->(range) { where(occurred_at: range) }

  def self.record!(user:, name:, mrr_delta_cents: 0, mrr_after_cents: 0, properties: {}, at: Time.current)
    create!(
      user: user,
      name: name,
      mrr_delta_cents: mrr_delta_cents.to_i,
      mrr_after_cents: mrr_after_cents.to_i,
      properties: properties.compact,
      occurred_at: at
    )
  end
end
