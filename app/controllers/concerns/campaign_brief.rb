# Reads a campaign brief out of request params, the same way for the signed-in
# API, the public preview and the MCP server.
#
# Accepts the brief nested under `brief` or at the top level, and the budget
# either as `budget_cents` or as a plain `budget` in major units ("500",
# "1,250.50", "$500").
module CampaignBrief
  extend ActiveSupport::Concern

  BRIEF_KEYS = %i[
    goal currency destination_url brand_name offer audience audience_notes
    starts_on ends_on days name track_conversions
  ].freeze
  SITE_KEYS = %i[title description brand audience].freeze

  private

  def brief_from_params(source = params)
    raw = source[:brief].presence || source
    raw = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
    raw = raw.with_indifferent_access

    brief = raw.slice(*BRIEF_KEYS).transform_values { |v| v.is_a?(String) ? v.strip : v }
    brief[:budget_cents] = budget_cents_from(raw)
    brief[:destination_url] = normalize_url(brief[:destination_url])
    brief[:site] = raw[:site].to_h.with_indifferent_access.slice(*SITE_KEYS) if raw[:site].respond_to?(:to_h) && raw[:site].present?
    brief.with_indifferent_access
  end

  def budget_cents_from(raw)
    return raw[:budget_cents].to_i if raw[:budget_cents].present?

    amount = raw[:budget].to_s.gsub(/[^\d.]/, "")
    amount.present? ? (amount.to_f * 100).round : 0
  end

  # People type "levelcode.ai". Give it a scheme rather than a validation error.
  def normalize_url(value)
    url = value.to_s.strip
    return url if url.blank? || url.match?(%r{\Ahttps?://}i)

    "https://#{url}"
  end

  def truthy?(value)
    ActiveModel::Type::Boolean.new.cast(value) == true
  end

  # Read the destination page, at most a few times a minute per caller.
  # Returns the SiteInspector result, or nil when throttled / not applicable.
  # The caller's own thin.ly page is read from their profile, with no fetch.
  def inspect_destination(brief, throttle_key: nil)
    url = brief[:destination_url]
    return nil if url.blank?

    own = OwnPage.site(current_user, url)
    return own if own
    return nil unless RequestThrottle.allow?(throttle_key || "inspect:user:#{current_user&.id}", limit: 12, period: 60)

    SiteInspector.call(url)
  end
end
