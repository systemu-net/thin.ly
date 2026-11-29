# Builds the destination URLs behind tracked links.
#
#   TrackedUrl.with_utm("https://levelcode.ai", source: "reddit", medium: "paid_social", campaign: "launch")
#   TrackedUrl.with_click_id("https://levelcode.ai/?utm_source=reddit", "9fK2…")
#
# Both leave the path, fragment and unrelated query parameters untouched, and
# both return the input unchanged when it is not a URL they can parse — a
# redirect must never fail because of attribution.
module TrackedUrl
  CLICK_ID_PARAM = "tly_cid".freeze
  UTM_KEYS = %w[utm_source utm_medium utm_campaign utm_content utm_term].freeze

  module_function

  def with_utm(url, source:, medium:, campaign:, content: nil, term: nil)
    merge(url,
      "utm_source" => source, "utm_medium" => medium, "utm_campaign" => campaign,
      "utm_content" => content, "utm_term" => term)
  end

  def with_click_id(url, click_uid)
    return url if click_uid.blank?

    merge(url, CLICK_ID_PARAM => click_uid)
  end

  # Later values win over parameters already present in the URL.
  def merge(url, params)
    params = params.compact_blank.transform_values(&:to_s)
    return url if params.empty?

    uri = URI.parse(url.to_s)
    return url unless uri.is_a?(URI::HTTP)

    existing = URI.decode_www_form(uri.query.to_s).reject { |key, _value| params.key?(key) }
    uri.query = URI.encode_www_form(existing + params.to_a)
    uri.to_s
  rescue URI::InvalidURIError, ArgumentError
    url
  end
end
