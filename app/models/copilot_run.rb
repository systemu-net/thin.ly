# == Schema Information
#
# Table name: copilot_runs
#
#  id               :bigint           not null, primary key
#  input_tokens     :integer          default(0), not null
#  kind             :string           not null
#  model            :string
#  output_tokens    :integer          default(0), not null
#  created_at       :datetime         not null
#  link_campaign_id :bigint
#  user_id          :bigint           not null
#
# Indexes
#
#  index_copilot_runs_on_link_campaign_id        (link_campaign_id)
#  index_copilot_runs_on_user_id                 (user_id)
#  index_copilot_runs_on_user_id_and_created_at  (user_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (link_campaign_id => link_campaigns.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id)
#

# One AI call made on a customer's behalf. Counted per calendar month for the
# plan quota (PlanEntitlements) and kept as the record of what the AI layer
# costs to run.
class CopilotRun < ApplicationRecord
  KINDS = %w[plan creative debrief caption alt_text].freeze
  # Runs that don't use up the plan's AI allowance: alt text is how a photo
  # reaches someone who can't see it, and isn't rationed (CREATOR_PAGES.md §2).
  FREE_KINDS = %w[alt_text].freeze

  belongs_to :user
  belongs_to :link_campaign, optional: true

  validates :kind, inclusion: { in: KINDS }

  before_create { self.created_at ||= Time.current }

  scope :this_month, -> { where(created_at: Time.current.beginning_of_month..) }
end
