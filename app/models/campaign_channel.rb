# == Schema Information
#
# Table name: campaign_channels
#
#  id               :bigint           not null, primary key
#  benchmark        :jsonb            not null
#  budget_cents     :bigint           default(0), not null
#  checklist        :jsonb            not null
#  creative         :jsonb            not null
#  forecast         :jsonb            not null
#  key              :string           not null
#  kind             :string           default("paid"), not null
#  launch_url       :string
#  launched_at      :datetime
#  name             :string           not null
#  position         :integer          default(0), not null
#  rationale        :text
#  status           :string           default("planned"), not null
#  targeting        :jsonb            not null
#  utm_medium       :string
#  utm_source       :string
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  link_campaign_id :bigint           not null
#
# Indexes
#
#  index_campaign_channels_on_link_campaign_id               (link_campaign_id)
#  index_campaign_channels_on_link_campaign_id_and_key       (link_campaign_id,key) UNIQUE
#  index_campaign_channels_on_link_campaign_id_and_position  (link_campaign_id,position)
#
# Foreign Keys
#
#  fk_rails_...  (link_campaign_id => link_campaigns.id) ON DELETE => cascade
#

# One place a campaign's budget goes ("Reddit Ads, $180") or one free placement
# ("Email to your list"). Owns its tracked links, its launch kit and its share
# of the money.
class CampaignChannel < ApplicationRecord
  KINDS = %w[paid owned earned offline].freeze
  STATUSES = %w[planned live paused completed skipped].freeze
  KEY_FORMAT = /\A[a-z0-9_]{2,40}\z/

  belongs_to :link_campaign
  has_many :links, dependent: :nullify
  has_many :spends, class_name: "CampaignSpend", dependent: :destroy
  # conversions.campaign_channel_id is ON DELETE SET NULL in the database: a
  # conversion outlives the channel that earned it.
  has_many :conversions

  validates :key, presence: true, format: { with: KEY_FORMAT }, uniqueness: { scope: :link_campaign_id }
  validates :name, presence: true, length: { maximum: 80 }
  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :budget_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  before_save :stamp_launch, if: -> { will_save_change_to_status? && status == "live" && launched_at.nil? }

  scope :ordered, -> { order(:position, :id) }
  scope :paid, -> { where(kind: "paid") }

  def paid? = kind == "paid"
  def live? = status == "live"
  def started? = %w[live paused completed].include?(status)

  def checklist_done_count
    Array(checklist).count { |step| step["done"] }
  end

  private

  def stamp_launch
    self.launched_at = Time.current
  end
end
