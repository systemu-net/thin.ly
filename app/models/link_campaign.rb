# == Schema Information
#
# Table name: link_campaigns
#
#  id                :bigint           not null, primary key
#  accent_color      :string           default("#7c3aed"), not null
#  audience          :string
#  audience_notes    :text
#  brand_name        :string
#  budget_cents      :bigint           default(0), not null
#  currency          :string           default("USD"), not null
#  default           :boolean          default(FALSE), not null
#  description       :text
#  destination_url   :string
#  ends_on           :date
#  goal              :string
#  kpi_target        :integer
#  launched_at       :datetime
#  name              :string           not null
#  offer             :text
#  plan              :jsonb            not null
#  starts_on         :date
#  state             :string           default("active"), not null
#  track_conversions :boolean          default(TRUE), not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  user_id           :bigint           not null
#
# Indexes
#
#  index_link_campaigns_on_accent_color      (accent_color)
#  index_link_campaigns_on_user_id           (user_id)
#  index_link_campaigns_on_user_id_and_goal  (user_id,goal)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class LinkCampaign < ApplicationRecord
  # `draft` is a guided campaign that has been planned but not launched yet.
  STATES = %w[draft active paused archived expired].freeze
  HEX_COLOR = /\A#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})\z/
  CURRENCIES = %w[USD EUR GBP CAD AUD].freeze

  belongs_to :user
  has_many :links, dependent: :nullify
  has_many :channels, -> { order(:position, :id) }, class_name: "CampaignChannel", dependent: :destroy, inverse_of: :link_campaign
  has_many :spends, class_name: "CampaignSpend", dependent: :destroy
  # conversions.link_campaign_id is ON DELETE SET NULL in the database: a
  # conversion stays with its link when the campaign that grouped it is gone.
  has_many :conversions
  has_many :pixel_attachments, as: :attachable, dependent: :destroy
  has_many :tracking_pixels, through: :pixel_attachments

  validates :name, presence: true
  validates :state, inclusion: { in: STATES }
  validates :accent_color, format: { with: HEX_COLOR }
  validates :goal, inclusion: { in: CampaignCatalog::GOALS.keys }, allow_nil: true
  validates :audience, inclusion: { in: CampaignCatalog::AUDIENCES.keys }, allow_nil: true
  validates :budget_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: CampaignPlanner::MAX_BUDGET_CENTS }
  validates :currency, inclusion: { in: CURRENCIES }
  validate :destination_is_a_url
  validate :ends_after_start
  validate :budget_covers_channels, if: -> { persisted? && will_save_change_to_budget_cents? }

  scope :active, -> { where(state: "active") }
  scope :guided, -> { where.not(goal: nil) }

  # A guided campaign has a goal and a budget, so thin.ly can plan and judge
  # it. A classic campaign (goal nil) is a named group of links.
  def guided? = goal.present?

  def days
    return nil unless starts_on && ends_on

    (ends_on - starts_on).to_i + 1
  end

  # Pause all links in this campaign.
  def pause_all!(user: nil, reason: nil)
    transition_links!("paused", user: user, reason: reason || "Campaign paused")
  end

  # Resume all paused links in this campaign.
  def resume_all!(user: nil, reason: nil)
    transition_links!("active", user: user, reason: reason || "Campaign resumed")
  end

  # Expire all links in this campaign.
  def expire_all!(user: nil, reason: nil)
    transition_links!("expired", user: user, reason: reason || "Campaign expired")
  end

  private

  def destination_is_a_url
    return if destination_url.blank?

    uri = URI.parse(destination_url)
    errors.add(:destination_url, "must be a full http(s) URL") unless uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    errors.add(:destination_url, "must be a full http(s) URL")
  end

  # Lowering the budget below what the channels already hold would leave a
  # plan that cannot be paid for; the channels have to come down first.
  def budget_covers_channels
    allocated = channels.sum(:budget_cents)
    return if budget_cents.to_i >= allocated

    errors.add(:budget_cents, "is below the #{allocated / 100} already allocated to channels — lower a channel first")
  end

  def ends_after_start
    return unless starts_on && ends_on

    errors.add(:ends_on, "must be on or after the start date") if ends_on < starts_on
  end

  def transition_links!(new_state, user: nil, reason: nil)
    transaction do
      links.where.not(state: new_state).find_each do |link|
        link.transition_to!(new_state, user: user, reason: reason)
      end
      update!(state: new_state == "active" ? "active" : new_state)
    end
  end
end
