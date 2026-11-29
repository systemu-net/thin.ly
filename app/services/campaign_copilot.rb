# The AI layer over CampaignPlanner. The planner decides the money; the copilot
# writes the words: ad copy sized to each platform, sharper targeting, and the
# reasoning a specialist would give for the plan.
#
# It never changes budgets, forecasts or benchmarks — those stay deterministic
# and auditable — and every string it returns is length-checked against the
# platform limit before it is merged.
#
# Optional by design: with no ANTHROPIC_API_KEY, or on any API failure, callers
# keep the planner's template copy (see #enhance returning the plan untouched
# via Unavailable).
#
# The model depends on the plan (AiModels): Free writes with Claude Sonnet 5.5,
# paid plans with Claude Opus 5.5. Both retry a declined request on another
# model server-side (FALLBACK_BETA).
class CampaignCopilot
  FALLBACK_BETA = "server-side-fallback-2026-07-01".freeze
  MAX_TOKENS = 16_000
  TIMEOUT_SECONDS = 90

  class Unavailable < StandardError; end

  PLAN_SYSTEM = <<~PROMPT.freeze
    You are the campaign strategist inside thin.ly, a platform that turns a marketing budget into a
    measured campaign. A customer has given a brief and thin.ly has already decided the channel mix
    and the budget split. Your job is the part that needs judgement and craft: explain the plan the
    way an experienced performance marketer would explain it to a first-time advertiser, and write
    ad copy they can paste straight into each platform.

    The customer may never have run an ad before. They are trusting this plan with real money, so
    accuracy matters more than enthusiasm:
    - Use only facts present in the brief or the page excerpt. Never invent prices, discounts,
      customer counts, awards, guarantees, rankings or the word "free". If the brief does not say
      it, the copy does not claim it.
    - Each channel lists character limits. Stay inside them — copy that is too long is unusable.
      A limit of 0 means that field does not exist on that platform: return an empty list for it.
    - Write natively for each platform. Reddit titles read like a person posting, not an advert.
      Search headlines mirror what someone would type. LinkedIn speaks to the job, not the person.
      Email subject lines are the "headline"; newsletter and creator copy is a short brief the
      publisher can adapt.
    - Give three headlines and two bodies per channel where the field exists, each taking a
      genuinely different angle (the problem, the outcome, the proof or the curiosity), so the
      customer can test them against each other.
    - "why" is one or two sentences on why THIS channel suits THIS audience and goal — specific,
      not generic praise for the platform.
    - "targeting" is three to five concrete starting points for that platform's targeting screen,
      specific to this product (named communities, job titles, keywords, interests).
    - "summary" is two or three sentences on the overall strategy, including why the budget is
      concentrated the way it is.
    - "audience_insight" is one or two sentences on what this audience responds to and what puts
      them off.
    - "watch_outs" are two or three honest risks for this specific campaign and how to spot them
      early.
    Write in plain, confident language. No hype, no emoji, no exclamation marks.
  PROMPT

  PLAN_SCHEMA = {
    type: "object",
    additionalProperties: false,
    required: %w[summary audience_insight watch_outs channels],
    properties: {
      summary: { type: "string" },
      audience_insight: { type: "string" },
      watch_outs: { type: "array", items: { type: "string" } },
      channels: {
        type: "array",
        items: {
          type: "object",
          additionalProperties: false,
          required: %w[key why targeting headlines bodies cta],
          properties: {
            key: { type: "string" },
            why: { type: "string" },
            targeting: { type: "array", items: { type: "string" } },
            headlines: { type: "array", items: { type: "string" } },
            bodies: { type: "array", items: { type: "string" } },
            cta: { type: "string" }
          }
        }
      }
    }
  }.freeze

  DEBRIEF_SYSTEM = <<~PROMPT.freeze
    You are the campaign analyst inside thin.ly. You are given the live numbers of one marketing
    campaign: budget, spend, real (bot-filtered) visitors, conversions and a per-channel breakdown.
    Write the debrief an honest, experienced analyst would give the person paying for it.

    - Lead with the single most important thing the numbers say.
    - Use the actual figures. Do not round away bad news and do not congratulate without cause.
    - Where the data is too thin to judge (few visitors, spend only estimated, no conversion
      tracking), say so plainly instead of drawing a conclusion.
    - "do_next" are concrete actions ordered by impact, each naming the channel and the amount
      where relevant.
    Plain language, no hype, no emoji.
  PROMPT

  DEBRIEF_SCHEMA = {
    type: "object",
    additionalProperties: false,
    required: %w[headline what_happened do_next],
    properties: {
      headline: { type: "string" },
      what_happened: { type: "array", items: { type: "string" } },
      do_next: { type: "array", items: { type: "string" } }
    }
  }.freeze

  def self.configured?
    api_key.present?
  end

  def self.api_key
    ENV["ANTHROPIC_API_KEY"].presence || Rails.application.credentials.dig(:anthropic_api_key)
  end

  def initialize(user: nil, client: nil)
    @user = user
    @client = client
  end

  # Returns a copy of `plan` with AI-written words merged in.
  # Raises Unavailable when the AI layer cannot be used right now.
  def enhance(plan, brief: {}, site: {}, campaign: nil)
    data = ask(PLAN_SYSTEM, PLAN_SCHEMA, plan_request(plan, brief, site), kind: "plan", campaign: campaign)
    merge(plan, data)
  end

  # => { "headline" => …, "what_happened" => […], "do_next" => […] }
  def debrief(report, campaign: nil)
    data = ask(DEBRIEF_SYSTEM, DEBRIEF_SCHEMA, debrief_request(report), kind: "debrief", campaign: campaign)
    {
      "headline" => data["headline"].to_s.squish.truncate(240),
      "what_happened" => Array(data["what_happened"]).map { |s| s.to_s.squish.truncate(400) }.compact_blank.first(6),
      "do_next" => Array(data["do_next"]).map { |s| s.to_s.squish.truncate(400) }.compact_blank.first(6),
      "generated_at" => Time.current.iso8601
    }
  end

  private

  def client
    @client ||= begin
      key = self.class.api_key
      raise Unavailable, "The AI copilot is not configured on this server." if key.blank?

      Anthropic::Client.new(api_key: key)
    end
  end

  def ask(system_prompt, schema, user_content, kind:, campaign: nil)
    model = AiModels.model_for(@user, kind)
    request = {
      model: model,
      max_tokens: MAX_TOKENS,
      output_config: { effort: :low, format: { type: :json_schema, schema: schema } },
      system_: system_prompt,
      messages: [ { role: "user", content: user_content } ],
      request_options: { timeout: TIMEOUT_SECONDS }
    }
    request.merge!(betas: [ FALLBACK_BETA ], fallbacks: :default) if AiModels.server_fallback?(model)
    response = client.beta.messages.create(**request)

    raise Unavailable, "The AI copilot declined this brief." if response.stop_reason == :refusal
    raise Unavailable, "The AI copilot ran out of room. Try again." if response.stop_reason == :max_tokens

    text = response.content.filter_map { |block| block.text if block.type == :text }.join
    data = JSON.parse(text)
    record_run(kind, response, campaign)
    data
  rescue JSON::ParserError
    raise Unavailable, "The AI copilot returned something we could not read. Try again."
  rescue Anthropic::Errors::RateLimitError
    raise Unavailable, "The AI copilot is busy right now. Try again in a minute."
  rescue Anthropic::Errors::AuthenticationError, Anthropic::Errors::PermissionDeniedError => e
    Rails.logger.error("[CampaignCopilot] credentials rejected: #{e.class}: #{e.message}")
    raise Unavailable, "The AI copilot is not configured on this server."
  rescue Anthropic::Errors::APIConnectionError
    raise Unavailable, "We could not reach the AI copilot. Try again."
  rescue Anthropic::Errors::APIError => e
    Rails.logger.error("[CampaignCopilot] #{e.class}: #{e.message}")
    raise Unavailable, "The AI copilot is unavailable right now. Your plan still works without it."
  end

  def record_run(kind, response, campaign)
    return unless @user

    CopilotRun.create!(
      user: @user, link_campaign: campaign, kind: kind, model: response.model.to_s,
      input_tokens: response.usage&.input_tokens.to_i, output_tokens: response.usage&.output_tokens.to_i
    )
  rescue StandardError => e
    Rails.logger.warn("[CampaignCopilot] could not record run: #{e.class}: #{e.message}")
  end

  # ── Requests ───────────────────────────────────────────────────────────────

  def plan_request(plan, brief, site)
    payload = {
      brand: plan["brand_name"],
      destination: brief[:destination_url] || brief["destination_url"],
      what_they_offer: (brief[:offer] || brief["offer"]).presence,
      goal: plan.dig("goal", "label"),
      audience: plan.dig("audience", "label"),
      audience_notes: plan.dig("audience", "notes"),
      budget: plan.dig("budget", "total_cents").to_i / 100.0,
      currency: plan.dig("budget", "currency"),
      days: plan.dig("schedule", "days"),
      page_excerpt: {
        title: site["title"], description: site["description"], headings: site["headings"]
      }.compact_blank,
      channels: Array(plan["channels"]).map do |ch|
        {
          key: ch["key"], name: ch["name"], kind: ch["kind"], placement: ch["placement"],
          budget: ch["budget_cents"].to_i / 100.0,
          headline_limit: ch.dig("creative", "limits", "headline"),
          body_limit: ch.dig("creative", "limits", "body"),
          call_to_action_default: ch.dig("creative", "cta")
        }
      end
    }.compact_blank
    "Here is the brief and the plan thin.ly has built. Write the strategy notes and the copy for every channel listed, using each channel's `key` exactly as given.\n\n#{JSON.pretty_generate(payload)}"
  end

  def debrief_request(report)
    slim = {
      campaign: report[:campaign]&.slice(:name, :goal_label, :audience_label, :budget_cents, :currency, :days, :days_elapsed, :days_left),
      totals: report[:totals],
      pacing: report[:pacing],
      goal_progress: report[:goal_progress],
      channels: Array(report[:channels]).map do |ch|
        ch.slice(:name, :kind, :status, :budget_cents, :spend_cents, :spend_source, :visitors, :bots,
                 :conversions, :cost_per_visitor_cents, :cost_per_conversion_cents, :benchmark, :verdict)
      end
    }
    "All money is in cents. Write the debrief for this campaign.\n\n#{JSON.pretty_generate(slim)}"
  end

  # ── Merge ──────────────────────────────────────────────────────────────────

  def merge(plan, data)
    merged = plan.deep_dup
    by_key = Array(data["channels"]).index_by { |c| c["key"].to_s }

    merged["channels"] = Array(merged["channels"]).map do |channel|
      ai = by_key[channel["key"]] or next channel

      limits = channel.dig("creative", "limits") || {}
      headlines = within(ai["headlines"], limits["headline"], 6)
      bodies = within(ai["bodies"], limits["body"], 6)
      # Keep the template for any field the model returned nothing usable for.
      creative = channel["creative"].merge(
        "headlines" => headlines.presence || channel.dig("creative", "headlines"),
        "bodies" => bodies.presence || channel.dig("creative", "bodies"),
        "cta" => ai["cta"].to_s.squish.truncate(30).presence || channel.dig("creative", "cta"),
        "source" => headlines.any? || bodies.any? ? "ai" : channel.dig("creative", "source")
      )

      channel.merge(
        "why" => ai["why"].to_s.squish.truncate(500).presence || channel["why"],
        "targeting" => Array(ai["targeting"]).map { |t| t.to_s.squish.truncate(160) }.compact_blank.first(6).presence || channel["targeting"],
        "creative" => creative
      )
    end

    merged["summary"] = data["summary"].to_s.squish.truncate(900).presence || merged["summary"]
    merged["audience"] = (merged["audience"] || {}).merge("insight" => data["audience_insight"].to_s.squish.truncate(500).presence)
    merged["watch_outs"] = Array(data["watch_outs"]).map { |w| w.to_s.squish.truncate(400) }.compact_blank.first(4)
    merged["generated_by"] = "ai"
    merged
  end

  # Copy over a platform's limit is worse than no copy: drop it rather than
  # truncate mid-thought. limit 0 = the field does not exist; nil = unlimited.
  def within(items, limit, max)
    return [] if limit == 0

    Array(items).map { |s| s.to_s.squish }.compact_blank
      .select { |s| limit.nil? || s.length <= limit }
      .uniq.first(max)
  end
end
