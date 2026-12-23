# Where a thin.ly signup came from: a sales rep's or a customer's referral code
# (`ref`), UTM tags, the first page they landed on and the site that sent them.
#
# The browser keeps the first arrival for 30 days and sends it with the signup
# request; this module cleans it into a small, bounded hash before it reaches
# the database. The cockpit credits reps and referrers from `params.ref`.
#
# The shape matches what LevelCode stores in the same column, so both products'
# reports can read it: { "source", "params" => {...}, "landing", "referrer" }.
module SignupAttribution
  PARAM_KEYS = %w[ref utm_source utm_medium utm_campaign utm_content].freeze
  REF_FORMAT = /\A[a-z0-9_.\-]{1,40}\z/

  module_function

  # Cleans the client-supplied blob. nil for organic or unusable input, so the
  # column stays empty rather than holding noise.
  def sanitize(raw)
    hash = coerce(raw)
    return nil unless hash.is_a?(Hash)

    source_params = hash["params"].is_a?(Hash) ? hash["params"] : hash
    params = {}
    PARAM_KEYS.each do |key|
      value = clean(source_params[key], 120)
      value = value.downcase if key == "ref"
      next if value.blank?
      next if key == "ref" && !value.match?(REF_FORMAT)

      params[key] = value
    end
    return nil if params.empty?

    {
      "source" => params["ref"] ? "ref" : clean(params["utm_source"], 40).presence || "other",
      "params" => params,
      "landing" => clean(hash["landing"], 300).presence,
      "referrer" => clean(hash["referrer"], 300).presence,
      "recorded_at" => Time.current.utc.iso8601
    }.compact
  end

  # First touch only: a user who signed up months ago and comes back through a
  # referral link was not acquired by it.
  def stamp!(user, raw)
    return unless user&.persisted? && user.signup_attribution.blank?

    attribution = sanitize(raw)
    return if attribution.nil?

    # Resolve once, even if a rename is in flight. A missing owner is an
    # explicit JSON null, not a credit for whoever takes this handle later.
    if (ref = attribution.dig("params", "ref"))
      attribution["referral_profile_id"] = Profile.where("LOWER(handle) = ?", ref).pick(:id)
    end
    user.update_column(:signup_attribution, attribution)
  rescue StandardError => e
    # Attribution is bookkeeping; it must never fail a signup that succeeded.
    Rails.logger.warn("[signup attribution] not stored for user #{user&.id}: #{e.class}: #{e.message}")
  end

  def ref_of(user)
    user&.signup_attribution&.dig("params", "ref").presence
  end

  def coerce(raw)
    raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
    raw = JSON.parse(raw) if raw.is_a?(String) && raw.bytesize <= 4_000
    raw.is_a?(Hash) ? raw.deep_stringify_keys : nil
  rescue JSON::ParserError
    nil
  end

  # Control characters out first (a value ends up in emails and headers), then clamp.
  def clean(value, limit)
    return "" unless value.is_a?(String) || value.is_a?(Symbol) || value.is_a?(Numeric)

    value.to_s.gsub(/[[:cntrl:]]/, " ").squeeze(" ").strip[0, limit].to_s
  end
end
