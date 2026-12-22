# == Schema Information
#
# Table name: conversions
#
#  id                  :bigint           not null, primary key
#  currency            :string           default("USD"), not null
#  event_name          :string           default("conversion"), not null
#  metadata            :jsonb            not null
#  occurred_at         :datetime         not null
#  source              :string           default("pixel"), not null
#  value_cents         :bigint           default(0), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  campaign_channel_id :bigint
#  click_id            :bigint
#  external_id         :string
#  link_campaign_id    :bigint
#  link_id             :bigint           not null
#
# Indexes
#
#  index_conversions_on_campaign_channel_id               (campaign_channel_id)
#  index_conversions_on_click_id                          (click_id)
#  index_conversions_on_link_campaign_id                  (link_campaign_id)
#  index_conversions_on_link_campaign_id_and_occurred_at  (link_campaign_id,occurred_at)
#  index_conversions_on_link_event_external_id            (link_id,event_name,external_id) UNIQUE WHERE (external_id IS NOT NULL)
#  index_conversions_on_link_id                           (link_id)
#
# Foreign Keys
#
#  fk_rails_...  (campaign_channel_id => campaign_channels.id) ON DELETE => nullify
#  fk_rails_...  (click_id => clicks.id) ON DELETE => nullify
#  fk_rails_...  (link_campaign_id => link_campaigns.id) ON DELETE => nullify
#  fk_rails_...  (link_id => links.id) ON DELETE => cascade
#

# Something valuable that happened after a click: a signup, a lead, a sale.
# Tied back to the link, channel and campaign that earned it, so the report can
# answer "what did this dollar buy?" rather than "how many people clicked?".
class Conversion < ApplicationRecord
  # `support` is written only by Support#mark_paid! — a paid creator support
  # credited to the click that brought the supporter. `membership` is written
  # only by Membership#recount! — a paying member, credited the same way.
  SOURCES = %w[pixel api mcp support membership shop].freeze
  EVENT_FORMAT = /\A[a-z0-9_]{1,40}\z/
  MAX_PER_CLICK = 25

  belongs_to :link
  belongs_to :link_campaign, optional: true
  belongs_to :campaign_channel, optional: true
  belongs_to :click, optional: true

  validates :event_name, format: { with: EVENT_FORMAT }
  validates :value_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 10_000_000_000 }
  validates :currency, format: { with: /\A[A-Z]{3}\z/ }
  validates :source, inclusion: { in: SOURCES }
  validates :external_id, length: { maximum: 120 }
  validates :occurred_at, presence: true

  # Records a conversion for a click, attributing it to the click's link,
  # channel and campaign. Idempotent on (link, event, external_id): the same
  # order reported twice returns the first row instead of counting again.
  #
  # Returns [conversion, created?]. Returns [nil, false] when the click has
  # already hit the per-click ceiling (a runaway or hostile page).
  def self.record_for_click!(click, event_name: "conversion", value_cents: 0, currency: nil,
                             external_id: nil, source: "pixel", metadata: {}, occurred_at: nil)
    link = click.link
    event = normalize_event(event_name)
    external = external_id.to_s.strip.presence&.first(120)

    if external
      existing = where(link_id: link.id, event_name: event, external_id: external).first
      return [ existing, false ] if existing
    end
    return [ nil, false ] if where(click_id: click.id).count >= MAX_PER_CLICK

    conversion = create!(
      link: link,
      link_campaign_id: link.link_campaign_id,
      campaign_channel_id: link.campaign_channel_id,
      click: click,
      event_name: event,
      value_cents: [ value_cents.to_i, 0 ].max,
      currency: resolve_currency(currency, link),
      external_id: external,
      source: source,
      metadata: metadata.is_a?(Hash) ? metadata.first(12).to_h : {},
      occurred_at: occurred_at || Time.current
    )
    [ conversion, true ]
  rescue ActiveRecord::RecordNotUnique
    [ where(link_id: link.id, event_name: event, external_id: external).first, false ]
  end

  def self.resolve_currency(code, link)
    code = code.to_s.upcase
    code.match?(/\A[A-Z]{3}\z/) ? code : (link.link_campaign&.currency.presence || "USD")
  end

  def self.normalize_event(name)
    cleaned = name.to_s.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "").first(40)
    cleaned.presence || "conversion"
  end
end
