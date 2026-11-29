# Turns a brief (and, optionally, the plan the customer just reviewed and
# edited) into a live campaign in one step: the campaign row, one channel per
# line of the plan, and a tracked short link for each channel with attribution
# already attached.
#
# The plan a browser sends back is never trusted for anything that matters:
# budgets are re-validated against the campaign total, the structure is rebuilt
# by CampaignPlanner from catalog data, and only the customer-editable words
# (copy, targeting notes, rationale) are carried over, cleaned and capped.
class CampaignLauncher
  class Error < StandardError
    attr_reader :status

    def initialize(message, status: :unprocessable_content)
      super(message)
      @status = status
    end
  end

  MAX_CHANNELS = 12
  ACCENTS = {
    "awareness" => "#7c3aed", "traffic" => "#2c5d8f", "leads" => "#2a7a5c", "signups" => "#6b4ba6",
    "sales" => "#b5613c", "event" => "#b54a31", "launch" => "#8a6f0d", "supporters" => "#b83a6b"
  }.freeze

  attr_reader :plan

  def self.call(**kwargs) = new(**kwargs).call

  # brief: goal, budget_cents, destination_url, brand_name, offer, audience,
  #        audience_notes, starts_on, ends_on, days, currency, name, site
  def initialize(user:, brief:, client_plan: nil)
    @user = user
    @brief = brief.to_h.with_indifferent_access
    @client_plan = client_plan.respond_to?(:to_unsafe_h) ? client_plan.to_unsafe_h : client_plan
    @client_plan = @client_plan.deep_stringify_keys if @client_plan.is_a?(Hash)
  end

  def call
    @plan = build_plan
    channels = plan.fetch("channels")
    raise Error, "A campaign needs at least one channel." if channels.empty?

    ensure_quota!(channels.size)

    campaign = nil
    links = []
    LinkCampaign.transaction do
      campaign = create_campaign
      channels.each do |entry|
        channel = create_channel(campaign, entry)
        links << create_link(campaign, channel, entry)
      end
    end

    enqueue_link_jobs(links)
    campaign
  rescue CampaignPlanner::InvalidBrief => e
    raise Error, e.message
  rescue ActiveRecord::RecordInvalid => e
    raise Error, e.record.errors.full_messages.to_sentence
  end

  # The plan this launcher would create, without creating anything.
  def preview
    build_plan
  rescue CampaignPlanner::InvalidBrief => e
    raise Error, e.message
  end

  private

  # ── Plan ───────────────────────────────────────────────────────────────────

  def build_plan
    budgets = client_channel_budgets
    if budgets
      raise Error, "Too many channels (maximum #{MAX_CHANNELS})." if budgets.size > MAX_CHANNELS
      if budgets.values.sum > @brief[:budget_cents].to_i
        raise Error, "The channel budgets add up to more than the campaign budget."
      end
    end

    # No page reading came with the brief: the customer's own thin.ly page is
    # known without one (otherwise the brand would be taken from "thin.ly").
    site = @brief[:site].presence || OwnPage.site(@user, @brief[:destination_url])

    planned = CampaignPlanner.new(
      goal: @brief[:goal], budget_cents: @brief[:budget_cents], destination_url: @brief[:destination_url],
      brand_name: @brief[:brand_name], offer: @brief[:offer], audience: @brief[:audience],
      audience_notes: @brief[:audience_notes], starts_on: @brief[:starts_on], ends_on: @brief[:ends_on],
      days: @brief[:days], currency: @brief[:currency].presence || "USD", name: @brief[:name],
      channel_budgets: budgets, site: clean_site(site)
    ).call

    overlay_client_words(planned)
  end

  def client_channel_budgets
    return nil unless @client_plan.is_a?(Hash)

    list = Array(@client_plan["channels"]).select { |c| c.is_a?(Hash) && CampaignCatalog::CHANNELS.key?(c["key"].to_s) }
    return nil if list.empty?

    list.to_h { |c| [ c["key"].to_s, [ c["budget_cents"].to_i, 0 ].max ] }
  end

  def clean_site(site)
    return {} unless site.respond_to?(:to_h)

    raw = site.respond_to?(:to_unsafe_h) ? site.to_unsafe_h : site.to_h
    raw.transform_keys(&:to_s).slice("title", "description", "brand", "audience")
       .transform_values { |v| clean(v, 300) }.compact
  end

  # Copy, targeting notes and rationale are the customer's (or the copilot's)
  # words; everything else in the plan comes from the planner.
  def overlay_client_words(planned)
    return planned unless @client_plan.is_a?(Hash)

    theirs = Array(@client_plan["channels"]).select { |c| c.is_a?(Hash) }.index_by { |c| c["key"].to_s }
    planned["channels"].each do |channel|
      edit = theirs[channel["key"]] or next

      creative = edit["creative"].is_a?(Hash) ? edit["creative"] : {}
      limits = channel.dig("creative", "limits") || {}
      channel["creative"]["headlines"] = clean_list(creative["headlines"], 6, 300) if creative.key?("headlines") && limits["headline"] != 0
      channel["creative"]["bodies"] = clean_list(creative["bodies"], 6, 600) if creative.key?("bodies") && limits["body"] != 0
      channel["creative"]["cta"] = clean(creative["cta"], 30) || channel["creative"]["cta"]
      channel["creative"]["source"] = creative["source"] if %w[template ai edited].include?(creative["source"])
      channel["why"] = clean(edit["why"], 500) || channel["why"]
      targeting = clean_list(edit["targeting"], 8, 160)
      channel["targeting"] = targeting if targeting.any?
    end

    planned["summary"] = clean(@client_plan["summary"], 900) || planned["summary"]
    planned["generated_by"] = "ai" if @client_plan["generated_by"] == "ai"
    watch_outs = clean_list(@client_plan["watch_outs"], 4, 400)
    planned["watch_outs"] = watch_outs if watch_outs.any?
    insight = clean(@client_plan.dig("audience", "insight"), 500)
    planned["audience"]["insight"] = insight if insight
    planned
  end

  def clean(value, max)
    value.to_s.gsub(/[[:cntrl:]]/, " ").squish.truncate(max).presence
  end

  def clean_list(values, max_items, max_length)
    Array(values).filter_map { |v| clean(v, max_length) }.uniq.first(max_items)
  end

  # ── Limits ─────────────────────────────────────────────────────────────────

  def ensure_quota!(links_needed)
    quota = @user.plan
    raise Error.new("Your account has no plan yet. Reload and try again.", status: :forbidden) unless quota

    if quota.campaigns_limit_exceeded?(@user)
      raise Error.new(
        "You've reached the #{quota.campaigns} campaigns included in the #{quota.name} plan. Upgrade to launch another.",
        status: :too_many_requests
      )
    end

    used = quota.links_created_within_last_30_days
    return if used + links_needed <= quota.links.to_i

    raise Error.new(
      "This campaign needs #{links_needed} tracked links and the #{quota.name} plan has #{[ quota.links.to_i - used, 0 ].max} left this month. Upgrade, or remove a channel.",
      status: :too_many_requests
    )
  end

  # ── Records ────────────────────────────────────────────────────────────────

  def create_campaign
    schedule = plan.fetch("schedule")
    stored_plan = plan.merge(
      "channels" => plan["channels"].map { |c| c.slice("key", "name", "kind", "budget_cents", "share", "forecast", "benchmark") }
    )

    @user.link_campaigns.create!(
      name: plan["name"].to_s.truncate(120),
      description: plan["summary"].to_s.truncate(1000),
      state: "active",
      accent_color: ACCENTS.fetch(plan.dig("goal", "key"), "#7c3aed"),
      goal: plan.dig("goal", "key"),
      audience: plan.dig("audience", "key"),
      audience_notes: plan.dig("audience", "notes"),
      budget_cents: plan.dig("budget", "total_cents"),
      currency: plan.dig("budget", "currency"),
      starts_on: schedule["starts_on"],
      ends_on: schedule["ends_on"],
      destination_url: @brief[:destination_url].to_s.strip,
      brand_name: plan["brand_name"].to_s.truncate(80),
      offer: clean(@brief[:offer], 600),
      plan: stored_plan,
      kpi_target: plan["kpis"].find { |k| k["key"] == "visitors" }&.dig("target"),
      track_conversions: track_conversions?,
      launched_at: Time.current
    )
  end

  # The click id on each visit is how a support or a membership is credited to
  # the link that brought it, so a goal counted in payments always keeps it.
  def track_conversions?
    return true if CampaignCatalog.conversion_events(plan.dig("goal", "key")).present?
    return true unless @brief.key?(:track_conversions)

    ActiveModel::Type::Boolean.new.cast(@brief[:track_conversions])
  end

  def create_channel(campaign, entry)
    campaign.channels.create!(
      key: entry["key"],
      name: entry["name"],
      kind: entry["kind"],
      status: "planned",
      budget_cents: entry["budget_cents"],
      position: entry["position"],
      utm_source: entry.dig("utm", "source"),
      utm_medium: entry.dig("utm", "medium"),
      creative: entry["creative"] || {},
      checklist: entry["checklist"] || [],
      targeting: entry["targeting"] || [],
      benchmark: entry["benchmark"] || {},
      forecast: entry["forecast"] || {},
      rationale: entry["why"],
      launch_url: entry["launch_url"]
    )
  end

  def create_link(campaign, channel, entry)
    url = TrackedUrl.with_utm(
      campaign.destination_url,
      source: entry.dig("utm", "source"), medium: entry.dig("utm", "medium"), campaign: entry.dig("utm", "campaign")
    )
    link = Link.create!(
      user: @user,
      original_url: url,
      title: "#{campaign.name} · #{channel.name}".truncate(140),
      link_campaign: campaign,
      campaign_channel: channel,
      governance_enabled: true,
      variant: "A"
    )
    @user.plan.api_requests.create!(logable: link)
    link
  end

  # Safe Browsing scan and QR generation run in the background, exactly as for
  # a link created by hand. A queue outage must not undo a launch.
  def enqueue_link_jobs(links)
    links.each do |link|
      LinkScannerJob.perform_async(link.id)
      QrCodeGeneratorJob.perform_async(link.id)
    end
  rescue StandardError => e
    Rails.logger.error("[CampaignLauncher] could not enqueue link jobs: #{e.class}: #{e.message}")
  end
end
