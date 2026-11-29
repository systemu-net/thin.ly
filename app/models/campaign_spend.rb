# == Schema Information
#
# Table name: campaign_spends
#
#  id                  :bigint           not null, primary key
#  amount_cents        :bigint           not null
#  note                :string
#  source              :string           default("manual"), not null
#  spent_on            :date             not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  campaign_channel_id :bigint           not null
#  link_campaign_id    :bigint           not null
#
# Indexes
#
#  index_campaign_spends_on_campaign_channel_id            (campaign_channel_id)
#  index_campaign_spends_on_link_campaign_id               (link_campaign_id)
#  index_campaign_spends_on_link_campaign_id_and_spent_on  (link_campaign_id,spent_on)
#
# Foreign Keys
#
#  fk_rails_...  (campaign_channel_id => campaign_channels.id) ON DELETE => cascade
#  fk_rails_...  (link_campaign_id => link_campaigns.id) ON DELETE => cascade
#

# A line in the money ledger: what the customer says they paid a channel on a
# given day. thin.ly never moves money; these figures are what turn clicks into
# cost per visitor and cost per conversion.
class CampaignSpend < ApplicationRecord
  SOURCES = %w[manual api mcp import].freeze

  belongs_to :link_campaign
  belongs_to :campaign_channel

  before_validation :inherit_campaign

  validates :amount_cents, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 100_000_000 }
  validates :spent_on, presence: true
  validates :source, inclusion: { in: SOURCES }
  validates :note, length: { maximum: 200 }
  validate :channel_belongs_to_campaign

  private

  def inherit_campaign
    self.link_campaign ||= campaign_channel&.link_campaign
    self.spent_on ||= Date.current
  end

  def channel_belongs_to_campaign
    return if campaign_channel.nil? || link_campaign.nil?

    errors.add(:campaign_channel, "does not belong to this campaign") if campaign_channel.link_campaign_id != link_campaign.id
  end
end
