# Turns a brief ("grow awareness of levelcode.ai among developers, $500, two
# weeks") into a concrete, launchable plan: which channels, how much on each,
# what to expect, what to say, and what to do on which day.
#
# Pure and deterministic — no database, no network, no AI. That is deliberate:
#   * it is instant and free, so the public landing page can plan for a visitor
#     before they have an account;
#   * the money maths (allocation, forecast) is never left to a language model;
#   * CampaignCopilot can then rewrite the *words* without touching the numbers.
#
# Returns a plain Hash with string keys, ready for JSON and for the
# link_campaigns.plan jsonb column.
class CampaignPlanner
  DEFAULT_DAYS = 14
  MIN_DAYS = 3
  MAX_DAYS = 90
  MAX_BUDGET_CENTS = 100_000_000
  # Held back so the customer can double down on the winner at the first
  # checkpoint instead of having committed everything on day one.
  RESERVE_SHARE = 0.10
  RESERVE_FROM_CENTS = 30_000
  # Below this, paid ads cannot buy enough clicks to tell a good channel from a
  # bad one. The honest plan is to keep the money.
  PAID_FLOOR_CENTS = 5_000
  MIN_FIT = 0.35
  VERSION = 1

  class InvalidBrief < StandardError; end

  CURRENCY_SYMBOLS = { "USD" => "$", "EUR" => "€", "GBP" => "£", "CAD" => "CA$", "AUD" => "A$" }.freeze

  WHY = {
    "meta_ads" => "%{audience} are on Facebook and Instagram every day, and Meta's targeting finds people like your best customers at a low cost per visit.",
    "google_search" => "These are people already typing the problem into Google. Fewer clicks than social, but each one arrives with intent.",
    "linkedin_ads" => "The only place you can buy attention by job title and company. Expensive per click, so it only earns its place when the buyer is a specific professional.",
    "reddit_ads" => "%{audience} gather in subject communities, and Reddit lets you buy attention inside the exact ones that match your product — usually cheaply.",
    "x_ads" => "Good for reaching people who follow the voices in your space, and a strong amplifier while something is new.",
    "tiktok_ads" => "The cheapest broad reach available right now, if you can make a short native-looking video.",
    "newsletter" => "A recommendation inside something your audience already chose to read. Fixed price, so the cost is known before you commit.",
    "creator" => "Borrowed trust: a mention from someone your audience already follows often converts better than an ad saying the same thing.",
    "organic_social" => "Free, and it gives paid traffic somewhere to see that you are real. Tracked separately so you can see what it adds.",
    "communities" => "Costs time, not money. A useful post where your audience already talks can out-perform every paid channel in the plan.",
    "email" => "The people who already said yes. Usually the highest-converting traffic you have — and it is free.",
    "qr_offline" => "Bridges print and in-person moments to something you can measure. One code per placement shows which one works."
  }.freeze

  # The "conversions" service, worded for a Supporters campaign.
  SUPPORTER_TRACKING = {
    own_page: "Every support and membership on your thin.ly page is credited to the link, channel and campaign that brought it — nothing to install.",
    elsewhere: "One snippet on your page reports each support back to the exact link that earned it."
  }.freeze
  # The "landing" service once the campaign is sending people to that page.
  OWN_PAGE_LANDING = "People land on your thin.ly page, where they can follow, support or join, and every visit is counted.".freeze

  attr_reader :goal, :budget_cents, :destination_url, :currency

  def self.call(**kwargs) = new(**kwargs).call

  def initialize(goal:, budget_cents:, destination_url:, brand_name: nil, offer: nil,
                 audience: nil, audience_notes: nil, starts_on: nil, ends_on: nil, days: nil,
                 currency: "USD", channel_budgets: nil, site: nil, name: nil)
    @goal = goal.to_s
    @budget_cents = budget_cents.to_i
    @destination_url = destination_url.to_s.strip
    @brand_name = brand_name.to_s.strip.presence
    @offer = offer.to_s.strip.presence
    @audience = audience.to_s.presence
    @audience_notes = audience_notes.to_s.strip.presence
    @starts_on = parse_date(starts_on)
    @ends_on = parse_date(ends_on)
    @days = days.presence&.to_i
    @currency = currency.to_s.upcase.presence || "USD"
    @channel_budgets = normalize_channel_budgets(channel_budgets)
    @site = (site || {}).to_h.transform_keys(&:to_s)
    @name = name.to_s.strip.presence

    validate!
  end

  def call
    channels = build_channels
    {
      "version" => VERSION,
      "generated_by" => "rules",
      "generated_at" => Time.current.iso8601,
      "name" => campaign_name,
      "brand_name" => brand_name,
      "summary" => summary(channels),
      "goal" => goal_block,
      "audience" => audience_block,
      "budget" => budget_block(channels),
      "schedule" => schedule_block,
      "channels" => channels,
      "services" => services,
      "forecast" => forecast_block(channels),
      "kpis" => kpis(channels),
      "timeline" => timeline,
      "assumptions" => assumptions
    }
  end

  def brand_name
    @brand_name ||= @site["brand"].presence || host_brand
  end

  def audience_key
    @audience_key ||=
      if CampaignCatalog::AUDIENCES.key?(@audience)
        @audience
      else
        @site["audience"].presence_in(CampaignCatalog::AUDIENCES.keys) || goal_meta[:audience] || CampaignCatalog::DEFAULT_AUDIENCE
      end
  end

  def days
    @resolved_days ||= begin
      d = @days
      d ||= (@ends_on - start_date).to_i + 1 if @ends_on
      (d || DEFAULT_DAYS).clamp(MIN_DAYS, MAX_DAYS)
    end
  end

  def start_date
    @start_date ||= [ @starts_on || Date.current, Date.current ].max
  end

  def end_date
    start_date + (days - 1)
  end

  def campaign_name
    @name || "#{brand_name} — #{goal_meta[:label]} (#{start_date.strftime('%b %Y')})"
  end

  def campaign_slug
    "#{brand_name}-#{goal}-#{start_date.strftime('%b%y')}".parameterize.presence || "campaign"
  end

  private

  # ── Validation ─────────────────────────────────────────────────────────────

  def validate!
    goals = CampaignCatalog.available_goal_keys.join(", ")
    raise InvalidBrief, "Pick a goal: #{goals}" unless CampaignCatalog::GOALS.key?(goal)
    unless CampaignCatalog.available?(goal)
      raise InvalidBrief, "A #{goal_meta[:label]} campaign counts support payments, which are not switched on for this thin.ly server yet. Pick a goal: #{goals}"
    end
    raise InvalidBrief, "Budget cannot be negative" if budget_cents.negative?
    raise InvalidBrief, "Budget is above the supported maximum" if budget_cents > MAX_BUDGET_CENTS

    uri = URI.parse(destination_url)
    raise InvalidBrief, "Destination must be a full http(s) URL" unless uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    raise InvalidBrief, "Destination must be a full http(s) URL"
  end

  def parse_date(value)
    return value if value.is_a?(Date)
    return nil if value.blank?

    Date.parse(value.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def normalize_channel_budgets(raw)
    return nil if raw.blank?

    pairs = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
    cleaned = pairs.each_with_object({}) do |(key, cents), out|
      next unless CampaignCatalog::CHANNELS.key?(key.to_s)

      out[key.to_s] = [ cents.to_i, 0 ].max
    end
    cleaned.presence
  end

  # ── Blocks ─────────────────────────────────────────────────────────────────

  def goal_meta = CampaignCatalog::GOALS.fetch(goal)
  def audience_meta = CampaignCatalog::AUDIENCES.fetch(audience_key)

  def goal_block
    {
      "key" => goal,
      "label" => goal_meta[:label],
      "metric_label" => goal_meta[:metric_label],
      "conversion_label" => goal_meta[:conversion_label],
      "ad_objective" => goal_meta[:ad_objective]
    }
  end

  def audience_block
    {
      "key" => audience_key,
      "label" => audience_meta[:label],
      "notes" => @audience_notes,
      "inferred" => @audience.blank? && @site["audience"].present?
    }
  end

  def schedule_block
    { "starts_on" => start_date.iso8601, "ends_on" => end_date.iso8601, "days" => days }
  end

  def budget_block(channels)
    media = channels.sum { |c| c["budget_cents"] }
    {
      "total_cents" => budget_cents,
      "currency" => currency,
      "media_cents" => media,
      "reserve_cents" => [ budget_cents - media, 0 ].max,
      "daily_cents" => (media.to_f / days).round,
      "days" => days
    }
  end

  # ── Channel selection and allocation ───────────────────────────────────────

  def build_channels
    allocation = @channel_budgets || allocate
    free_keys = @channel_budgets ? [] : free_channels

    keys = allocation.keys + free_keys.reject { |k| allocation.key?(k) }
    keys.each_with_index.map do |key, index|
      channel_entry(key, allocation[key].to_i, index)
    end
  end

  # => { "reddit_ads" => 18000, ... } summing to (budget - reserve).
  def allocate
    return {} if budget_cents < PAID_FLOOR_CENTS

    ranked = CampaignCatalog.paid_channel_keys
      .map { |key| [ key, CampaignCatalog.fit(key, audience_key, goal) ] }
      .select { |_key, score| score >= MIN_FIT }
      .sort_by { |key, score| [ -score, key ] }
    return {} if ranked.empty?

    media = budget_cents - reserve_cents
    # A channel whose learning floor is above the whole budget is not an option
    # at this size, however good the fit.
    affordable = ranked.select { |key, _score| CampaignCatalog.channel(key)[:floor] <= media }
    return {} if affordable.empty?

    chosen = affordable.first(max_paid_channels)

    # Spreading a small budget thin buys noise on every channel. Drop the
    # weakest channel until each survivor clears its own learning floor.
    loop do
      split = proportional_split(chosen, media)
      return split if chosen.size == 1 || split.all? { |key, cents| cents >= CampaignCatalog.channel(key)[:floor] }

      chosen = chosen[0...-1]
    end
  end

  def reserve_cents
    return 0 if budget_cents < RESERVE_FROM_CENTS || max_paid_channels < 2

    round_money(budget_cents * RESERVE_SHARE)
  end

  def max_paid_channels
    case budget_cents
    when 0...15_000 then 1
    when 15_000...50_000 then 2
    when 50_000...150_000 then 3
    when 150_000...500_000 then 4
    else 5
    end
  end

  # Weighted towards the best fit (score^1.5), rounded to tidy amounts, with the
  # rounding remainder given to the strongest channel so the sum is exact.
  def proportional_split(chosen, media)
    weights = chosen.to_h { |key, score| [ key, score**1.5 ] }
    total_weight = weights.values.sum
    split = weights.transform_values { |w| round_money(media * w / total_weight) }
    top = chosen.first.first
    split[top] += media - split.values.sum
    split
  end

  def round_money(cents)
    step = budget_cents >= 10_000 ? 500 : 100
    ((cents.to_f / step).round * step).to_i
  end

  def free_channels
    picks = [ "organic_social" ]
    picks << "communities" if %w[developers creators b2b].include?(audience_key) || goal == "launch"
    picks << "email" if %w[leads signups sales event launch supporters].include?(goal)
    picks << "qr_offline" if audience_key == "local" || goal == "event"
    picks.uniq.first(3)
  end

  def channel_entry(key, cents, index)
    meta = CampaignCatalog.channel(key)
    paid = meta[:kind] == "paid"
    {
      "key" => key,
      "name" => meta[:name],
      "detail" => meta[:detail],
      "kind" => meta[:kind],
      "position" => index,
      "budget_cents" => cents,
      "share" => budget_cents.positive? ? (cents.to_f / budget_cents).round(3) : 0.0,
      "daily_budget_cents" => (cents.to_f / days).round,
      "fit" => CampaignCatalog.fit(key, audience_key, goal),
      "why" => format(WHY.fetch(key), audience: audience_meta[:label]),
      "placement" => meta[:placement],
      "launch_url" => meta[:launch_url],
      "benchmark" => benchmark(meta),
      "forecast" => paid ? channel_forecast(meta, cents) : {},
      "utm" => { "source" => meta[:utm_source], "medium" => meta[:utm_medium], "campaign" => campaign_slug },
      "targeting" => CampaignCatalog.targeting_for(key, audience_key),
      "creative" => creative(key, meta),
      "checklist" => checklist(key, meta, cents)
    }
  end

  def benchmark(meta)
    out = {}
    out.merge!("cpc_low_cents" => meta[:cpc][0], "cpc_high_cents" => meta[:cpc][1]) if meta[:cpc]
    out.merge!("cpm_low_cents" => meta[:cpm][0], "cpm_high_cents" => meta[:cpm][1]) if meta[:cpm]
    out
  end

  def channel_forecast(meta, cents)
    return {} unless meta[:cpc] && cents.positive?

    out = {
      "clicks_low" => (cents.to_f / meta[:cpc][1]).floor,
      "clicks_high" => (cents.to_f / meta[:cpc][0]).floor
    }
    if meta[:cpm]
      out["impressions_low"] = (cents.to_f / meta[:cpm][1] * 1000).floor
      out["impressions_high"] = (cents.to_f / meta[:cpm][0] * 1000).floor
    end
    out
  end

  # ── Forecast and KPIs ──────────────────────────────────────────────────────

  def forecast_block(channels)
    paid = channels.select { |c| c["forecast"].present? }
    low = paid.sum { |c| c["forecast"]["clicks_low"].to_i }
    high = paid.sum { |c| c["forecast"]["clicks_high"].to_i }
    media = paid.sum { |c| c["budget_cents"] }

    out = {
      "clicks_low" => low,
      "clicks_high" => high,
      "impressions_low" => paid.sum { |c| c["forecast"]["impressions_low"].to_i },
      "impressions_high" => paid.sum { |c| c["forecast"]["impressions_high"].to_i },
      "cost_per_click_low_cents" => high.positive? ? (media.to_f / high).round : nil,
      "cost_per_click_high_cents" => low.positive? ? (media.to_f / low).round : nil
    }
    if (rate = goal_meta[:conversion_rate])
      out["conversions_low"] = (low * rate[0]).floor
      out["conversions_high"] = (high * rate[1]).floor
      out["conversion_rate_low"] = rate[0]
      out["conversion_rate_high"] = rate[1]
      out["conversion_label"] = goal_meta[:conversion_label]
    end
    out
  end

  # A target the customer can reasonably beat: 30% of the way up the range.
  def visitor_target(forecast)
    return 0 if forecast["clicks_high"].to_i.zero?

    low = forecast["clicks_low"]
    high = forecast["clicks_high"]
    (low + (high - low) * 0.3).round
  end

  def kpis(channels)
    forecast = forecast_block(channels)
    target = visitor_target(forecast)
    media = channels.sum { |c| c["budget_cents"] }
    list = []
    if target.positive?
      list << { "key" => "visitors", "label" => "Qualified visitors", "target" => target,
                "detail" => "Real people who arrived through your tracked links. Bots are not counted." }
      list << { "key" => "cost_per_visitor", "label" => "Cost per visitor", "target_cents" => (media.to_f / target).round,
                "detail" => "Media spend divided by qualified visitors. Lower is better." }
    else
      list << { "key" => "visitors", "label" => "Qualified visitors", "target" => 0,
                "detail" => "This plan uses free channels, so every visitor is upside." }
    end
    if forecast["conversions_high"].to_i.positive?
      conv_target = [ (target * goal_meta[:conversion_rate][0]).round, 1 ].max
      detail = if supporters_goal?
        "People who support you or become a member after arriving through these links. Payments on your thin.ly page are counted automatically."
      else
        "Counted once conversion tracking is installed on your site."
      end
      list << { "key" => "conversions", "label" => goal_meta[:conversion_label].capitalize, "target" => conv_target, "detail" => detail }
    end
    list
  end

  # A goal whose conversions are payments thin.ly records itself.
  def supporters_goal? = goal_meta[:conversion_events].present?

  # Does the campaign send people to a thin.ly @handle page? Read from the URL
  # alone, so the planner stays free of the database.
  def thin_ly_page? = SupportPayments.profile_url?(destination_url)

  # ── Narrative ──────────────────────────────────────────────────────────────

  def summary(channels)
    paid = channels.select { |c| c["kind"] == "paid" && c["budget_cents"].positive? }
    free = channels.reject { |c| c["kind"] == "paid" }
    reserve = budget_cents - channels.sum { |c| c["budget_cents"] }

    if paid.empty?
      lead = if budget_cents.positive?
        "#{money(budget_cents)} is below what paid ads need to buy enough clicks to learn anything, so we would rather you keep it."
      else
        "No budget needed to start."
      end
      return "#{lead} This plan reaches #{audience_meta[:label].downcase} through #{sentence(free.map { |c| c['name'] })} — each with its own tracked link, so you can see which free channel is worth paying to amplify later."
    end

    parts = paid.map { |c| "#{c['name']} (#{money(c['budget_cents'])})" }
    text = "With #{money(budget_cents)} over #{days} days, the strongest way to reach #{audience_meta[:label].downcase} is to concentrate on " \
           "#{paid.size == 1 ? 'one channel' : "#{paid.size} channels"} rather than spread thin: #{sentence(parts)}."
    if reserve.positive?
      release = paid.size == 1 ? "you release it if the channel is delivering visitors inside the planning range" : "you put it behind whichever channel is cheapest per real visitor"
      text += " #{money(reserve)} is held back on purpose — at the first checkpoint on #{checkpoint_date.strftime('%b %-d')} #{release}."
    end
    text += " #{sentence(free.map { |c| c['name'] })} run alongside at no cost." if free.any?
    text
  end

  # A Supporters campaign that sends people to a thin.ly page uses that page,
  # and its supports and memberships are tied to the links without any
  # snippet, so both services are simply on. Sent anywhere else, it needs the
  # snippet like any other goal.
  def services
    conversion_goal = goal_meta[:conversion_rate].present?
    on_own_page = supporters_goal? && thin_ly_page?
    states = {
      "strategy" => "included", "links" => "included", "creative" => "included", "launch_kit" => "included",
      "shield" => "included", "qr" => "included", "pacing" => "included",
      "conversions" => on_own_page ? "included" : (conversion_goal ? "setup" : "optional"),
      "pixels" => "optional", "landing" => on_own_page ? "included" : "optional", "automation" => "optional"
    }
    CampaignCatalog::SERVICES.map do |svc|
      entry = { "key" => svc[:key], "name" => svc[:name], "summary" => svc[:summary], "state" => states.fetch(svc[:key], "optional") }
      if svc[:key] == "conversions" && supporters_goal?
        entry.merge!("name" => "Supporter tracking", "summary" => SUPPORTER_TRACKING.fetch(on_own_page ? :own_page : :elsewhere))
      end
      entry["summary"] = OWN_PAGE_LANDING if svc[:key] == "landing" && on_own_page
      entry
    end
  end

  def checkpoint_date
    start_date + [ (days * 0.2).round, 2 ].max
  end

  def timeline
    mid = start_date + (days / 2)
    steps = [
      { "day" => 0, "date" => start_date.iso8601, "title" => "Launch",
        "detail" => "Publish each channel with its tracked link and mark it live here." }
    ]
    if checkpoint_date < end_date
      steps << { "day" => (checkpoint_date - start_date).to_i, "date" => checkpoint_date.iso8601, "title" => "First checkpoint",
                 "detail" => "Compare cost per real visitor. Release the reserve to the winner; cut anything more than twice as expensive." }
    end
    if mid > checkpoint_date && mid < end_date
      steps << { "day" => (mid - start_date).to_i, "date" => mid.iso8601, "title" => "Mid-campaign review",
                 "detail" => "Refresh the copy on anything that has slowed down. Check pacing against the budget." }
    end
    steps << { "day" => days - 1, "date" => end_date.iso8601, "title" => "Wrap-up",
               "detail" => "Read the final report: what each dollar bought, and what to repeat next time." }
    steps
  end

  def assumptions
    list = [
      "Cost-per-click figures are planning ranges for self-serve buying, not promises. Your measured cost replaces them as soon as real clicks and spend arrive.",
      "thin.ly never touches your ad accounts or your money. You launch in each platform with the kit; thin.ly measures every click."
    ]
    if supporters_goal?
      rate = goal_meta[:conversion_rate]
      counted = thin_ly_page? ? "Supports and memberships on your thin.ly page are counted as they happen" : "Report supports from your page with conversion tracking"
      list << "Expected #{goal_meta[:conversion_label]} are an estimate, not a promise: they assume #{rate_text(rate[0])}–#{rate_text(rate[1])}% of visitors " \
              "support you or become a member. #{counted}, so your real rate replaces it."
    elsif goal_meta[:conversion_rate]
      rate = goal_meta[:conversion_rate]
      list << "#{goal_meta[:conversion_label].capitalize} assume #{(rate[0] * 100).round(1)}–#{(rate[1] * 100).round(1)}% of visitors convert on your page. Install conversion tracking to see your real rate."
    end
    list
  end

  # 0.005 → "0.5", 0.02 → "2"
  def rate_text(fraction)
    ActiveSupport::NumberHelper.number_to_rounded(fraction * 100, precision: 1, strip_insignificant_zeros: true)
  end

  # ── Copy (template fallback — CampaignCopilot rewrites this with AI) ────────

  def pitch
    @pitch ||= begin
      raw = @offer || @site["description"].presence || @site["title"].presence || ""
      clean = raw.to_s.gsub(/\s+/, " ").strip
      clean = clean.split(/(?<=[.!?])\s/).first.to_s if clean.length > 140
      clean.chomp(".")
    end
  end

  def creative(key, meta)
    limits = meta[:limits] || {}
    cta = goal_meta[:cta]
    opener = { "awareness" => "Meet #{brand_name}", "traffic" => "Take a look at #{brand_name}",
               "leads" => "Talk to #{brand_name}", "signups" => "Try #{brand_name}", "sales" => "Get #{brand_name}",
               "event" => "Save your seat with #{brand_name}", "launch" => "New: #{brand_name}",
               "supporters" => "Support #{brand_name}" }.fetch(goal)

    # A limit of 0 means the platform has no such field (Reddit link ads have a
    # title and no body; a TikTok ad has text and no headline). nil = unlimited.
    headlines = if limits[:headline] == 0
      []
    else
      [
        pitch.present? ? "#{brand_name}: #{pitch}" : nil,
        opener,
        pitch.present? ? pitch : "A closer look at #{brand_name}"
      ].compact.map { |h| fit_text(h, limits[:headline]) }.uniq
    end

    bodies = if limits[:body] == 0
      []
    elsif supporters_goal?
      # A creator asks people to back the work, not to try a product.
      [
        pitch.present? ? "#{pitch}. If you enjoy it, you can support it." : "Enjoy what #{brand_name} makes? You can support it.",
        "#{brand_name} in one line: #{pitch.presence || 'take a look and decide for yourself'}."
      ].map { |b| fit_text(b, limits[:body]) }.uniq
    else
      [
        pitch.present? ? "#{pitch}. See how it works." : "#{brand_name} is worth two minutes of your time. See how it works.",
        "#{brand_name} in one line: #{pitch.presence || 'take a look and decide for yourself'}."
      ].map { |b| fit_text(b, limits[:body]) }.uniq
    end

    {
      "source" => "template",
      "headlines" => headlines,
      "bodies" => bodies,
      "cta" => cta,
      "limits" => { "headline" => limits[:headline], "body" => limits[:body] }
    }
  end

  # Trim to a platform limit on a word boundary. nil means "no limit".
  def fit_text(text, limit)
    return text if limit.nil? || text.length <= limit

    cut = text[0, limit - 1]
    cut = cut[0, cut.rindex(" ") || cut.length] if text[limit - 1] != " "
    "#{cut.strip.chomp(',').chomp(':')}…"
  end

  # ── Launch checklists ──────────────────────────────────────────────────────

  def checklist(key, meta, cents)
    daily = money((cents.to_f / days).round)
    total = money(cents)
    window = "#{start_date.strftime('%b %-d')} – #{end_date.strftime('%b %-d')}"
    objective = goal_meta[:ad_objective]

    steps =
      case key
      when "meta_ads"
        [ [ "Create the campaign", "In Ads Manager choose the #{objective} objective." ],
          [ "Set budget and dates", "Daily budget #{daily}, running #{window} (#{total} in total)." ],
          [ "Define the audience", "Use the targeting suggestions in this kit. Keep the audience above 500k people." ],
          [ "Build the ad", "Paste a headline and primary text from this kit. Use the tracked link as the website URL." ],
          [ "Publish, then mark it live here", "Meta reviews ads for up to 24 hours before they deliver." ] ]
      when "google_search"
        [ [ "Create a Search campaign", "Goal: #{objective}. Turn OFF Display Network and Search Partners." ],
          [ "Set budget and dates", "Daily budget #{daily}, running #{window} (#{total} in total)." ],
          [ "Add keywords", "10–20 exact-match keywords from the targeting suggestions, plus the negative keywords." ],
          [ "Write the ad", "Headlines are 30 characters, descriptions 90. Use the tracked link as the final URL." ],
          [ "Publish, then mark it live here", "Check the search terms report on day 3 and add negatives." ] ]
      when "linkedin_ads"
        [ [ "Create a campaign", "Objective: #{objective}. Format: single image ad." ],
          [ "Define the audience", "Job titles or functions from this kit. Aim for 50k–300k members; switch OFF Audience Expansion." ],
          [ "Set budget and dates", "Daily budget #{daily}, running #{window} (#{total} in total). Manual CPC bidding." ],
          [ "Build the ad", "Paste the intro text and headline from this kit. Use the tracked link as the destination." ],
          [ "Publish, then mark it live here", "LinkedIn is the most expensive click in this plan — judge it on quality at the first checkpoint." ] ]
      when "reddit_ads"
        [ [ "Create a campaign", "Objective: #{objective}." ],
          [ "Pick communities", "Choose 3–6 from the targeting suggestions. Narrow beats broad on Reddit." ],
          [ "Set budget and dates", "Daily budget #{daily}, running #{window} (#{total} in total)." ],
          [ "Write the post", "Use a headline from this kit — plain and conversational, not an advert. Tracked link as the destination." ],
          [ "Publish, then mark it live here", "Leave comments on and answer them; replies lift performance." ] ]
      when "x_ads"
        [ [ "Create a campaign", "Objective: #{objective} (website traffic)." ],
          [ "Define the audience", "Follower lookalikes and keywords from this kit." ],
          [ "Set budget and dates", "Daily budget #{daily}, running #{window} (#{total} in total)." ],
          [ "Write the post", "Paste the post text from this kit and attach the tracked link." ],
          [ "Publish, then mark it live here", "Promote the organic post that already did best if you have one." ] ]
      when "tiktok_ads"
        [ [ "Create a campaign", "Objective: #{objective}." ],
          [ "Set budget and dates", "Daily budget #{daily}, running #{window} (#{total} in total)." ],
          [ "Make the video", "9–15 seconds, vertical, the product in the first two seconds. No polish needed." ],
          [ "Add the link", "Use the tracked link as the destination URL and the call to action from this kit." ],
          [ "Publish, then mark it live here", "Do not edit for three days — every edit restarts learning." ] ]
      when "newsletter"
        [ [ "Shortlist 3 newsletters", "Ones your audience already reads. Ask each for the click counts of their last three sponsors." ],
          [ "Book the slot", "Budget #{total}. Divide the price by their usual clicks — walk away above the planning range." ],
          [ "Send the copy", "Headline, body and the tracked link from this kit. Ask them not to rewrite the link." ],
          [ "Mark it live here on send day", "Most clicks arrive within 48 hours of the send." ] ]
      when "creator"
        [ [ "Shortlist creators", "Audience match matters more than size. Check their last posts get real replies." ],
          [ "Agree the deal", "Budget #{total}, fixed price, one post, your tracked link in the first line or bio." ],
          [ "Send the brief", "Give them the key message from this kit and let them say it in their own voice." ],
          [ "Mark it live here when it goes up", "Give each creator their own link so you can compare them." ] ]
      when "organic_social"
        [ [ "Post the announcement", "Use the copy in this kit with the tracked link." ],
          [ "Post twice more during the campaign", "A different angle each time: the problem, the proof, the offer." ],
          [ "Mark it live here", "Pin the best performer for the rest of the campaign." ] ]
      when "communities"
        [ [ "Pick 3 places", "Where the problem you solve is actually discussed. Read each community's rules first." ],
          [ "Write a useful post", "Lead with what you made and why. Put the tracked link once, near the end." ],
          [ "Stay for the replies", "Answering questions in the first two hours decides how far the post travels." ] ]
      when "email"
        [ [ "Write the email", "One message, one link. Use the subject line and body in this kit." ],
          [ "Send it", "Use the tracked link for every button and text link." ],
          [ "Resend to non-openers after 3 days", "A new subject line, the same link." ] ]
      when "qr_offline"
        [ [ "Download the QR code", "From this channel's tracked link. Scans are counted separately from clicks." ],
          [ "Place it", "Counter cards, packaging, posters, slides. Add a five-word reason to scan next to it." ],
          [ "Use one code per placement", "Add another link to this channel for each location so you can compare them." ] ]
      else
        [ [ "Publish with the tracked link", "Then mark this channel live here." ] ]
      end

    steps.each_with_index.map do |(label, detail), i|
      { "key" => "step_#{i + 1}", "label" => label, "detail" => detail, "done" => false }
    end
  end

  # ── Formatting helpers ─────────────────────────────────────────────────────

  def money(cents)
    symbol = CURRENCY_SYMBOLS[currency] || "#{currency} "
    precision = (cents % 100).zero? ? 0 : 2
    "#{symbol}#{ActiveSupport::NumberHelper.number_to_rounded(cents / 100.0, precision: precision, delimiter: ',')}"
  end

  def sentence(items)
    items.to_sentence(two_words_connector: " and ", last_word_connector: " and ")
  end

  def host_brand
    host = URI.parse(destination_url).host.to_s.sub(/\Awww\./, "")
    host.split(".").first.to_s.capitalize.presence || "Your brand"
  rescue URI::InvalidURIError
    "Your brand"
  end
end
