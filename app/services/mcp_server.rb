# thin.ly as a Model Context Protocol server: the tools an AI agent needs to
# create tracked links, plan and launch a campaign, read back what the money
# bought, and make and schedule photo posts on the creator's page.
#
# Transport-agnostic on purpose. McpController feeds it one decoded JSON-RPC
# message at a time over Streamable HTTP; a spec can drive it with plain
# hashes. It holds no state between messages, so any app instance can answer
# any request.
#
#   server = McpServer.new(user: user, base_url: "https://thin.ly")
#   server.handle("jsonrpc" => "2.0", "id" => 1, "method" => "tools/list")
class McpServer
  # Newest first. A client asking for a revision we know gets it echoed back;
  # anything else is answered with the newest we speak.
  PROTOCOL_VERSIONS = %w[2025-11-25 2025-06-18 2025-03-26 2024-11-05].freeze
  SERVER_INFO = { name: "thinly", title: "thin.ly", version: "1.0.0" }.freeze
  INSTRUCTIONS = <<~TEXT.squish.freeze
    thin.ly turns a marketing budget into a measured campaign. Use plan_campaign to see what a budget
    would buy before committing, launch_campaign to create the campaign with one tracked short link per
    channel, and get_campaign_report to read real (bot-filtered) visitors, spend, cost per visitor and
    the recommended next action. Use shorten_url for a single tracked link. Money is always given in
    major units (dollars, not cents). thin.ly never spends money or touches ad accounts: the user
    publishes ads themselves using the tracked links. On the creator's own page, create_post makes a
    photo post from links to its photos (at least one photo and a caption; there are no text-only
    posts) and can schedule it; get_calendar and list_posts show what went out and what's coming,
    and reschedule_post and unschedule_post move a post that hasn't gone out yet.
  TEXT

  PARSE_ERROR = -32_700
  INVALID_REQUEST = -32_600
  METHOD_NOT_FOUND = -32_601
  INVALID_PARAMS = -32_602
  INTERNAL_ERROR = -32_603

  # Raised by a tool to return a readable failure to the model (isError: true).
  class ToolError < StandardError; end

  GOALS = CampaignCatalog::GOALS.keys.freeze
  AUDIENCES = CampaignCatalog::AUDIENCES.keys.freeze

  POST_TIME = "ISO 8601 with its time zone, e.g. 2026-12-03T09:00:00-05:00 or 2026-12-03T14:00:00Z".freeze
  # An ISO 8601 time that says its offset; seconds are optional.
  POST_TIME_FORMAT = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})\z/i
  # How a photo's state reads to an agent (and whoever it tells).
  PHOTO_STATES = { "uploading" => "preparing", "uploaded" => "preparing", "processing" => "preparing", "ready" => "ready",
                   "held" => "waiting for a review", "failed" => "couldn't be used" }.freeze

  BRIEF_PROPERTIES = {
    goal: { type: "string", enum: GOALS, description: "What the campaign is for." },
    budget: { type: "number", minimum: 0, description: "Total budget in major currency units, e.g. 500 for $500." },
    destination_url: { type: "string", description: "The page the campaign sends people to." },
    audience: { type: "string", enum: AUDIENCES, description: "Who it should reach. Omit to let thin.ly infer it from the page." },
    brand_name: { type: "string", description: "Brand or product name. Omit to infer it from the page." },
    offer: { type: "string", description: "One sentence on what is being promoted. Used for ad copy." },
    days: { type: "integer", minimum: 3, maximum: 90, description: "Campaign length in days (default 14)." },
    currency: { type: "string", enum: LinkCampaign::CURRENCIES, description: "Default USD." }
  }.freeze

  TOOLS = [
    {
      name: "shorten_url",
      title: "Create a short link",
      description: "Create a tracked thin.ly short link for a URL. Optionally file it under a campaign and attach UTM parameters. Returns the short URL.",
      inputSchema: {
        type: "object",
        properties: {
          url: { type: "string", description: "The destination URL (http or https)." },
          title: { type: "string", description: "A label for the link in the dashboard." },
          campaign_id: { type: "integer", description: "File the link under this campaign." },
          utm_source: { type: "string" }, utm_medium: { type: "string" }, utm_campaign: { type: "string" },
          utm_content: { type: "string" }
        },
        required: [ "url" ]
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
      writes: true
    },
    {
      name: "list_links",
      title: "List short links",
      description: "List the account's short links, newest first, with click counts. Optionally filter by a search term matched against title and destination.",
      inputSchema: {
        type: "object",
        properties: {
          search: { type: "string" },
          limit: { type: "integer", minimum: 1, maximum: 50, description: "Default 20." }
        }
      },
      annotations: { readOnlyHint: true, openWorldHint: false }
    },
    {
      name: "get_link_stats",
      title: "Get link statistics",
      description: "Clicks for one short link: real visitors versus bots, QR scans, top countries and referrers, and a daily series.",
      inputSchema: {
        type: "object",
        properties: {
          short_code: { type: "string", description: "The 7-character code or the full short URL." },
          days: { type: "integer", minimum: 1, maximum: 180, description: "Look-back window. Default 30." }
        },
        required: [ "short_code" ]
      },
      annotations: { readOnlyHint: true, openWorldHint: false }
    },
    {
      name: "plan_campaign",
      title: "Plan a campaign",
      description: "Turn a goal and a budget into a plan: which channels, how much on each, expected visitors and cost per visitor, and the launch timeline. Nothing is saved and nothing is spent.",
      inputSchema: { type: "object", properties: BRIEF_PROPERTIES, required: %w[goal budget destination_url] },
      annotations: { readOnlyHint: true, openWorldHint: true }
    },
    {
      name: "launch_campaign",
      title: "Launch a campaign",
      description: "Create the campaign in thin.ly: one channel per line of the plan and one tracked short link per channel, ready to paste into ads. Does not publish ads or spend money — the user does that in each ad platform with the links returned here.",
      inputSchema: { type: "object", properties: BRIEF_PROPERTIES, required: %w[goal budget destination_url] },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
      writes: true
    },
    {
      name: "list_campaigns",
      title: "List campaigns",
      description: "List the account's campaigns with budget, spend so far, real visitors and how many channels are live.",
      inputSchema: { type: "object", properties: {} },
      annotations: { readOnlyHint: true, openWorldHint: false }
    },
    {
      name: "get_campaign_report",
      title: "Get a campaign report",
      description: "The live state of one campaign: budget pacing, real visitors, conversions, cost per visitor, a working/watch/cut verdict for each channel, and the recommended next actions.",
      inputSchema: {
        type: "object",
        properties: { campaign_id: { type: "integer" } },
        required: [ "campaign_id" ]
      },
      annotations: { readOnlyHint: true, openWorldHint: false }
    },
    {
      name: "log_spend",
      title: "Log ad spend",
      description: "Record what was actually paid to a channel, so cost per visitor uses real money instead of an estimate. This records a figure; it does not move money.",
      inputSchema: {
        type: "object",
        properties: {
          campaign_id: { type: "integer" },
          channel: { type: "string", description: "Channel key or name, e.g. reddit_ads or \"Reddit Ads\"." },
          amount: { type: "number", exclusiveMinimum: 0, description: "Amount in major currency units." },
          date: { type: "string", description: "YYYY-MM-DD. Defaults to today." },
          note: { type: "string" }
        },
        required: %w[campaign_id channel amount]
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
      writes: true
    },
    {
      name: "set_channel_status",
      title: "Set a channel's status",
      description: "Mark a campaign channel as live once its ad is published, or as paused, completed or skipped.",
      inputSchema: {
        type: "object",
        properties: {
          campaign_id: { type: "integer" },
          channel: { type: "string", description: "Channel key or name." },
          status: { type: "string", enum: CampaignChannel::STATUSES }
        },
        required: %w[campaign_id channel status]
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      writes: true
    },
    {
      name: "get_support_summary",
      title: "Get Support earnings",
      description: "What the account has earned on its @handle page: one-time support (totals, the last 30 days against the 30 before, goal progress) and, as figures of their own, members (earnings.members: how many have paid, what they paid, the same 30-day windows); and which links, campaign channels or referrers they came from. Sources count one-time supporters and members alike: a member is one supporter, at what they have paid so far, and `members` says how many of a source's supporters are members.",
      inputSchema: { type: "object", properties: {} },
      annotations: { readOnlyHint: true, openWorldHint: false }
    },
    {
      name: "record_conversion",
      title: "Record a conversion",
      description: "Credit a signup, lead or sale to the click that produced it, using the tly_cid value the destination page received.",
      inputSchema: {
        type: "object",
        properties: {
          click_id: { type: "string", description: "The tly_cid value from the landing URL." },
          event: { type: "string", description: "e.g. signup, lead, purchase. Default: conversion." },
          value: { type: "number", minimum: 0, description: "Order value in major currency units." },
          currency: { type: "string" },
          external_id: { type: "string", description: "Your order or user id; makes the call idempotent." }
        },
        required: [ "click_id" ]
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      writes: true
    },
    {
      name: "get_calendar",
      title: "Get the posts calendar",
      description: "The creator page's posts by day, between from and to (up to 45 days): what went out (published, or archived since) and what's scheduled to go out. Drafts have no day: list_posts with status \"draft\" shows them.",
      inputSchema: {
        type: "object",
        properties: {
          from: { type: "string", description: "A date (YYYY-MM-DD, from the start of that day) or an ISO 8601 time. Default: today." },
          to: { type: "string", description: "A date (YYYY-MM-DD, to the end of that day) or an ISO 8601 time. Default: 30 days after from." },
          time_zone: { type: "string", description: "IANA time zone for the dates and the days, e.g. America/New_York. Default UTC." }
        }
      },
      annotations: { readOnlyHint: true, openWorldHint: false }
    },
    {
      name: "list_posts",
      title: "List posts",
      description: "The creator page's posts with one status: scheduled (soonest first), draft, published (newest first) or archived, with each post's id for reschedule_post and unschedule_post.",
      inputSchema: {
        type: "object",
        properties: {
          status: { type: "string", enum: Post::STATUSES, description: "Default scheduled." },
          limit: { type: "integer", minimum: 1, maximum: 50, description: "Default 20." }
        }
      },
      annotations: { readOnlyHint: true, openWorldHint: false }
    },
    {
      name: "create_post",
      title: "Create a photo post",
      description: "Make a post on the creator's thin.ly page from links to its photos. Posts are photo posts: at least one photo and a caption; there are no text-only posts. " \
                   "Each photo must be a JPEG, PNG, WebP or HEIC of up to 25 MB at a public https link; thin.ly downloads it, prepares it and checks it. " \
                   "With scheduled_at the post is scheduled to go out then; without it, it's saved as a draft. If the photos are still being prepared after about " \
                   "#{PostFromLinks::READY_WAIT} seconds, a post with a time is saved as a draft that schedules itself as soon as they're ready. The reply says which happened.",
      inputSchema: {
        type: "object",
        properties: {
          photo_urls: { type: "array", items: { type: "string" }, minItems: 1, maxItems: Post::MAX_PHOTOS,
                        description: "https links to the photos, in the order they should appear (up to #{Post::MAX_PHOTOS})." },
          caption: { type: "string", maxLength: Post::CAPTION_LIMIT, description: "The caption, up to 2,200 characters. #tags in it become the post's tags." },
          alt_texts: { type: "array", items: { type: "string" }, maxItems: Post::MAX_PHOTOS,
                       description: "Alt text for each photo, in the same order: what it shows, for people who can't see it." },
          scheduled_at: { type: "string", description: "When it goes out: #{POST_TIME}. Omit to save a draft." }
        },
        required: %w[photo_urls caption]
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
      writes: true
    },
    {
      name: "reschedule_post",
      title: "Reschedule a post",
      description: "Move a scheduled post to a new time, or schedule a draft. A draft whose photos are still being prepared schedules itself for that time once they're ready. A post that's already out can't be moved.",
      inputSchema: {
        type: "object",
        properties: {
          post_id: { type: "integer", description: "From create_post, list_posts or get_calendar." },
          scheduled_at: { type: "string", description: "The new time: #{POST_TIME}." }
        },
        required: %w[post_id scheduled_at]
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      writes: true
    },
    {
      name: "unschedule_post",
      title: "Move a post back to drafts",
      description: "Stop a post that hasn't gone out yet from going out: it moves back to drafts, where it can be scheduled again. Nothing is deleted. A post that's already out stays out.",
      inputSchema: {
        type: "object",
        properties: { post_id: { type: "integer", description: "From create_post, list_posts or get_calendar." } },
        required: %w[post_id]
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      writes: true
    }
  ].freeze

  # `api_key` is the key the request came with (per-key limits); `read_only`
  # keeps a read-only key to the tools that only read.
  def initialize(user:, base_url:, read_only: false, api_key: nil)
    @user = user
    @base_url = base_url.to_s.chomp("/")
    @read_only = read_only
    @api_key = api_key
  end

  # One JSON-RPC message in, one response Hash out — or nil for a notification,
  # which by definition has no reply.
  def handle(message)
    return error(nil, INVALID_REQUEST, "Expected a JSON-RPC 2.0 request object") unless message.is_a?(Hash) && message["jsonrpc"] == "2.0"

    id = message["id"]
    method = message["method"].to_s
    return nil if id.nil? # notification (e.g. notifications/initialized)

    case method
    when "initialize" then result(id, initialize_result(message["params"]))
    when "ping" then result(id, {})
    when "tools/list" then result(id, { tools: listed_tools })
    when "tools/call" then call_tool(id, message["params"])
    when "resources/list" then result(id, { resources: [] })
    when "prompts/list" then result(id, { prompts: [] })
    else error(id, METHOD_NOT_FOUND, "Method not found: #{method}")
    end
  rescue StandardError => e
    Rails.logger.error("[McpServer] #{e.class}: #{e.message}\n#{e.backtrace&.first(5)&.join("\n")}")
    error(message.is_a?(Hash) ? message["id"] : nil, INTERNAL_ERROR, "Internal error")
  end

  private

  # ── Protocol ───────────────────────────────────────────────────────────────

  def result(id, payload) = { jsonrpc: "2.0", id: id, result: payload }
  def error(id, code, message) = { jsonrpc: "2.0", id: id, error: { code: code, message: message } }

  # A read-only key is shown only the tools it can use, and a campaign goal
  # only while this server can plan it (Supporters needs Support switched on).
  def listed_tools
    goals = CampaignCatalog.available_goal_keys
    TOOLS.reject { |tool| @read_only && tool[:writes] }.map do |tool|
      listed = tool.except(:writes)
      next listed unless listed.dig(:inputSchema, :properties, :goal)

      listed.deep_merge(inputSchema: { properties: { goal: { enum: goals } } })
    end
  end

  def initialize_result(params)
    requested = params.is_a?(Hash) ? params["protocolVersion"].to_s : ""
    {
      protocolVersion: PROTOCOL_VERSIONS.include?(requested) ? requested : PROTOCOL_VERSIONS.first,
      capabilities: { tools: { listChanged: false } },
      serverInfo: SERVER_INFO,
      instructions: INSTRUCTIONS
    }
  end

  def call_tool(id, params)
    return error(id, INVALID_PARAMS, "tools/call needs params.name") unless params.is_a?(Hash) && params["name"].present?

    tool = TOOLS.find { |t| t[:name] == params["name"] }
    return error(id, INVALID_PARAMS, "Unknown tool: #{params['name']}") unless tool

    args = params["arguments"].is_a?(Hash) ? params["arguments"] : {}
    missing = Array(tool.dig(:inputSchema, :required)).reject { |key| args[key].present? || args[key] == 0 }
    raise ToolError, "Missing required argument#{'s' if missing.size > 1}: #{missing.join(', ')}" if missing.any?
    raise ToolError, "This API key is read-only, so it cannot use #{tool[:name]}. Create a full-access key in thin.ly → Developers." if tool[:writes] && @read_only

    summary, data = send("tool_#{tool[:name]}", args)
    result(id, {
      content: [ { type: "text", text: "#{summary}\n\n#{JSON.pretty_generate(data)}" } ],
      structuredContent: data,
      isError: false
    })
  rescue ToolError, CampaignLauncher::Error, CampaignPlanner::InvalidBrief, PostFromLinks::Error, PostComposer::Invalid => e
    result(id, { content: [ { type: "text", text: e.message } ], isError: true })
  rescue ActiveRecord::RecordInvalid => e
    result(id, { content: [ { type: "text", text: e.record.errors.full_messages.to_sentence } ], isError: true })
  end

  # ── Tools: links ───────────────────────────────────────────────────────────

  def tool_shorten_url(args)
    quota = @user.plan
    raise ToolError, "The #{quota.name} plan's #{quota.links} links for this month are used up. Upgrade at #{@base_url}/plans." if quota.links_limit_exceeded?

    campaign = args["campaign_id"].present? ? find_campaign(args["campaign_id"]) : nil
    url = normalize_url(args["url"])
    if args["utm_source"].present?
      url = TrackedUrl.with_utm(url, source: args["utm_source"], medium: args["utm_medium"].presence || "referral",
                                     campaign: args["utm_campaign"].presence || campaign&.name&.parameterize || "thinly",
                                     content: args["utm_content"])
    end

    attributes = { title: args["title"].to_s.squish.first(140).presence }
    attributes[:link_campaign_id] = campaign.id if campaign
    link = LinkCreator.call(user: @user, url: url, attributes: attributes.compact)
    raise ToolError, link.errors.full_messages.to_sentence.presence || "That URL could not be shortened." if link.errors.any? || !link.persisted?

    [ "Short link created: #{link.shortened_url}", link_json(link) ]
  end

  def tool_list_links(args)
    scope = @user.links.order(created_at: :desc)
    if args["search"].present?
      term = "%#{ActiveRecord::Base.sanitize_sql_like(args['search'].to_s.strip)}%"
      scope = scope.where("title ILIKE ? OR original_url ILIKE ?", term, term)
    end
    links = scope.limit((args["limit"] || 20).to_i.clamp(1, 50)).to_a
    [ "#{links.size} link#{'s' unless links.size == 1}.", { links: links.map { |l| link_json(l) } } ]
  end

  def tool_get_link_stats(args)
    code = args["short_code"].to_s.strip.split("/").last.to_s.split("?").first
    link = @user.links.find_by(lookup_code: code) or raise ToolError, "No link with code #{code.inspect} on this account."

    days = (args["days"] || 30).to_i.clamp(1, 180)
    clicks = link.clicks.where(created_at: days.days.ago..)
    humans = clicks.where(is_bot: [ false, nil ])
    top = ->(column) { humans.where.not(column => [ nil, "" ]).group(column).order(Arel.sql("COUNT(*) DESC")).limit(5).count }

    data = {
      link: link_json(link),
      window_days: days,
      clicks: clicks.count,
      visitors: humans.count,
      bots: clicks.where(is_bot: true).count,
      qr_scans: clicks.where(source: "qr").count,
      conversions: link.conversions.where(occurred_at: days.days.ago..).count,
      top_countries: top.call(:country_name),
      top_referrers: top.call(:referrer),
      daily_visitors: humans.group(Arel.sql("DATE(clicks.created_at)")).count.transform_keys(&:to_s).sort.to_h
    }
    [ "#{data[:visitors]} real visitors and #{data[:bots]} bot hits in the last #{days} days.", data ]
  end

  # ── Tools: campaigns ───────────────────────────────────────────────────────

  def tool_plan_campaign(args)
    plan = CampaignLauncher.new(user: @user, brief: brief_from(args)).preview
    [ plan["summary"], compact_plan(plan) ]
  end

  def tool_launch_campaign(args)
    campaign = CampaignLauncher.call(user: @user, brief: brief_from(args))
    report = CampaignReport.call(campaign)
    data = {
      campaign_id: campaign.id,
      name: campaign.name,
      dashboard_url: "#{@base_url}/campaigns/#{campaign.id}",
      budget: major(campaign.budget_cents),
      currency: campaign.currency,
      starts_on: campaign.starts_on, ends_on: campaign.ends_on,
      channels: report[:channels].map do |ch|
        { key: ch[:key], name: ch[:name], kind: ch[:kind], budget: major(ch[:budget_cents]),
          daily_budget: major(ch[:daily_budget_cents]), tracked_link: ch[:links].first&.dig(:short_url),
          ad_platform_url: ch[:launch_url], headlines: Array(ch[:creative]["headlines"]).first(3) }
      end,
      next_step: "Publish each channel in its ad platform using its tracked_link as the destination, then call set_channel_status with status \"live\"."
    }
    [ "Campaign \"#{campaign.name}\" is created with #{data[:channels].size} tracked links. Nothing has been spent yet.", data ]
  end

  def tool_list_campaigns(_args)
    campaigns = @user.link_campaigns.order(created_at: :desc).limit(50).to_a
    cards = CampaignReport.cards(campaigns.select(&:guided?))
    data = campaigns.map do |c|
      card = cards[c.id] || {}
      { id: c.id, name: c.name, state: c.state, guided: c.guided?, goal: c.goal, budget: major(c.budget_cents),
        currency: c.currency, spend: major(card[:spend_cents].to_i), visitors: card[:visitors],
        conversions: card[:conversions], channels_live: card[:channels_live], channels_total: card[:channels_total],
        starts_on: c.starts_on, ends_on: c.ends_on, dashboard_url: "#{@base_url}/campaigns/#{c.id}" }.compact
    end
    [ "#{data.size} campaign#{'s' unless data.size == 1}.", { campaigns: data } ]
  end

  def tool_get_campaign_report(args)
    campaign = find_campaign(args["campaign_id"])
    report = CampaignReport.call(campaign)
    totals = report[:totals]
    data = {
      campaign: report[:campaign].slice(:id, :name, :state, :goal_label, :audience_label, :currency, :starts_on, :ends_on, :days_left),
      dashboard_url: "#{@base_url}/campaigns/#{campaign.id}",
      totals: {
        budget: major(totals[:budget_cents]), spend: major(totals[:spend_cents]), spend_source: totals[:spend_source],
        visitors: totals[:visitors], bots_filtered: totals[:bots], conversions: totals[:conversions],
        cost_per_visitor: major(totals[:cost_per_visitor_cents]), cost_per_conversion: major(totals[:cost_per_conversion_cents])
      },
      pacing: report[:pacing].slice(:status, :message),
      goal_progress: report[:goal_progress].slice(:current, :target),
      channels: report[:channels].map do |ch|
        { key: ch[:key], name: ch[:name], status: ch[:status], budget: major(ch[:budget_cents]), spend: major(ch[:spend_cents]),
          spend_source: ch[:spend_source], visitors: ch[:visitors], conversions: ch[:conversions],
          cost_per_visitor: major(ch[:cost_per_visitor_cents]), verdict: ch[:verdict][:label], reason: ch[:verdict][:reason],
          tracked_links: ch[:links].map { |l| l[:short_url] } }
      end,
      next_actions: report[:insights].map { |i| { title: i[:title], detail: i[:body] } }
    }
    headline = "#{totals[:visitors]} real visitors for #{money(campaign, totals[:spend_cents])} of #{money(campaign, totals[:budget_cents])}. #{report[:pacing][:message]}"
    [ headline, data ]
  end

  def tool_log_spend(args)
    campaign = find_campaign(args["campaign_id"])
    channel = find_channel(campaign, args["channel"])
    spend = channel.spends.create!(
      link_campaign: campaign,
      amount_cents: (args["amount"].to_f * 100).round,
      spent_on: parse_date(args["date"]) || Date.current,
      note: args["note"].to_s.squish.first(200).presence,
      source: "mcp"
    )
    total = channel.spends.sum(:amount_cents)
    [ "Logged #{money(campaign, spend.amount_cents)} on #{channel.name}. Total logged for this channel: #{money(campaign, total)} of #{money(campaign, channel.budget_cents)}.",
      { spend_id: spend.id, channel: channel.key, amount: major(spend.amount_cents), channel_total: major(total), channel_budget: major(channel.budget_cents) } ]
  end

  def tool_set_channel_status(args)
    campaign = find_campaign(args["campaign_id"])
    channel = find_channel(campaign, args["channel"])
    channel.update!(status: args["status"])
    [ "#{channel.name} is now #{channel.status}.", { channel: channel.key, status: channel.status, launched_at: channel.launched_at } ]
  end

  def tool_record_conversion(args)
    click = Click.joins(:link).where(links: { user_id: @user.id }).find_by(uid: args["click_id"].to_s)
    raise ToolError, "No click with that id on this account's links." unless click

    conversion, created = Conversion.record_for_click!(
      click, event_name: args["event"].presence || "conversion", value_cents: (args["value"].to_f * 100).round,
      currency: args["currency"], external_id: args["external_id"], source: "mcp"
    )
    raise ToolError, "This click has reached its conversion limit." unless conversion

    [ created ? "Conversion recorded." : "Already recorded — nothing changed.",
      { conversion_id: conversion.id, event: conversion.event_name, value: major(conversion.value_cents),
        campaign_id: conversion.link_campaign_id, created: created } ]
  end

  # ── Tools: creator Support ─────────────────────────────────────────────────

  def tool_get_support_summary(_args)
    profile = @user.profile or raise ToolError, "This account has no public profile yet."

    board = SupportPayments::Dashboard.new(@user, profile)
    earnings = board.earnings
    members = earnings[:members]
    page = profile.support_page
    currency = page&.currency || "USD"
    live = SupportPayments.live_page(profile).present?

    data = {
      live: live,
      public_url: profile.public_url,
      currency: currency,
      platform_fee_percent: PlanEntitlements.support_fee(@user)[:percent],
      earnings: {
        total: major(earnings[:total_cents]),
        last_30_days: major(earnings[:last_30_days_cents]),
        previous_30_days: major(earnings[:previous_30_days_cents]),
        supporters: earnings[:supporters_count],
        # Not part of the figures above: members' money, on its own.
        members: {
          count: members[:count],
          paid: major(members[:paid_cents]),
          last_30_days: major(members[:last_30_days_cents]),
          previous_30_days: major(members[:previous_30_days_cents])
        }
      },
      goal: page&.goal? ? { title: page.goal_title, target: major(page.goal_amount_cents), raised: major(earnings[:goal_raised_cents]) } : nil,
      sources: board.sources.map do |s|
        { kind: s[:kind], label: s[:label], amount: major(s[:amount_cents]), supporters: s[:supporters], members: s[:members] }
      end
    }.compact

    top = data[:sources].first
    headline = "#{SupportPayments.money(earnings[:total_cents], currency)} from #{earnings[:supporters_count]} supporter#{'s' unless earnings[:supporters_count] == 1}"
    if members[:count].positive?
      headline += " and #{SupportPayments.money(members[:paid_cents], currency)} from #{members[:count]} member#{'s' unless members[:count] == 1}"
    end
    headline += "."
    headline += " Most came through #{top[:label]}." if top
    headline += " Support is not live on this page yet." unless live
    [ headline, data ]
  end

  # ── Tools: posts on the creator's page ─────────────────────────────────────

  def tool_get_calendar(args)
    profile = posting_profile
    zone = time_zone(args["time_zone"])
    from = calendar_edge(args["from"], zone, "from") || zone.now.beginning_of_day
    to = calendar_edge(args["to"], zone, "to", end_of_day: true) || from + 30.days
    raise ToolError, "from must be before to." unless from < to
    raise ToolError, "The calendar shows up to #{Api::V1::PostsController::CALENDAR_DAYS} days at a time." if to - from > Api::V1::PostsController::CALENDAR_DAYS.days

    limit = Api::V1::PostsController::CALENDAR_LIMIT
    rows = profile.posts.on_calendar(from, to).includes(:photos, link: :custom_domain).limit(limit + 1).to_a
    more = rows.size > limit
    rows = rows.first(limit)
    stats = PostPresenter.stats_for(rows)
    days = rows.group_by { |post| post_time(post).in_time_zone(zone).to_date }.map do |date, posts|
      { date: date.iso8601, posts: posts.map { |post| calendar_post_json(post, zone, stats[post.id]) } }
    end
    scheduled = rows.count(&:scheduled?)
    drafts = profile.posts.where(status: "draft").count

    data = { from: from.iso8601, to: to.iso8601, time_zone: zone_name(zone), posted: rows.size - scheduled, scheduled: scheduled,
             drafts_not_on_calendar: drafts, more: more, days: days }
    headline = "#{rows.size - scheduled} posted and #{scheduled} scheduled between #{from.strftime('%a %-d %b')} and " \
               "#{(to - 1.second).strftime('%a %-d %b %Y')} (#{zone_name(zone)})."
    if drafts.positive?
      headline += drafts == 1 ? " 1 draft isn't on the calendar" : " #{drafts} drafts aren't on the calendar"
      headline += "; list_posts with status \"draft\" shows #{drafts == 1 ? 'it' : 'them'}."
    end
    [ headline, data ]
  end

  def tool_list_posts(args)
    profile = posting_profile
    status = args["status"].presence || "scheduled"
    raise ToolError, "status must be one of #{Post::STATUSES.join(', ')}." unless Post::STATUSES.include?(status)

    limit = (args["limit"] || 20).to_i.clamp(1, 50)
    rows = profile.posts.where(status: status).includes(:photos, link: :custom_domain)
                  .order(Api::V1::PostsController::ORDER.fetch(status)).limit(limit).to_a
    counts = Post::STATUSES.index_with(0).merge(profile.posts.group(:status).count)
    order = { "scheduled" => ", soonest first", "published" => ", newest first" }[status].to_s
    headline = rows.empty? ? "No #{status} posts." : "#{rows.size} of #{counts[status]} #{status} post#{'s' unless counts[status] == 1}#{order}."
    [ headline, { status: status, counts: counts, posts: rows.map { |post| post_json(post) } } ]
  end

  def tool_create_post(args)
    profile = posting_profile
    at, offset = args["scheduled_at"].present? ? future_time(args["scheduled_at"]) : nil
    maker = PostFromLinks.new(profile: profile, photo_urls: args["photo_urls"], caption: args["caption"],
                              alt_texts: args["alt_texts"], scheduled_at: at)
    maker.validate!
    raise ToolError, PostThrottle::MESSAGE unless PostThrottle.allow?(user: @user, api_key: @api_key)

    made = maker.call
    post = made.post
    headline =
      case made.outcome
      when :scheduled
        "Scheduled to go out on @#{profile.handle}'s page #{say_time(post.scheduled_at, offset)}. Its link works from now on: #{post.short_url}"
      when :waiting
        "Saved as a draft for now: its photos are still being prepared. It schedules itself for #{say_time(at, offset)} as soon as they're " \
        "ready, usually within a minute. If they aren't ready by then, it stays in drafts and the creator gets a notice."
      when :held
        "Saved as a draft: a photo is waiting for a review before it can be posted. It schedules itself for #{say_time(at, offset)} " \
        "once the review allows it. If that time comes first, it stays in drafts and the creator gets a notice."
      else
        if at # a photo failed, or the plan's cap filled up, in the moment between saving and scheduling
          "Saved as a draft, but it couldn't be scheduled. #{post.photo_problem || 'The creator has a notice saying why.'}"
        elsif post.photos.all?(&:ready?) then "Saved as a draft."
        else "Saved as a draft. Its photos are still being prepared."
        end
      end
    [ headline, post_json(post).merge(outcome: made.outcome.to_s) ]
  end

  def tool_reschedule_post(args)
    post = find_post(args["post_id"])
    at, offset = future_time(args["scheduled_at"])
    raise ToolError, "This post is already out, so it can't be moved." if post.published? || post.archived?

    if post.draft? && PendingSchedule.waiting_photos?(post)
      outcome = PendingSchedule.wait!(post, at)
      post.reload
      headline =
        if outcome == :scheduled then "Scheduled for #{say_time(at, offset)}."
        elsif post.schedule_when_ready_at.nil? then "It couldn't be scheduled, so it stays in drafts: #{post.photo_problem || 'try again in a moment.'}"
        elsif post.photos.any?(&:held?) then "A photo is waiting for a review, so it stays a draft for now and schedules itself for #{say_time(at, offset)} once the review allows it."
        else "Its photos are still being prepared, so it stays a draft for now and schedules itself for #{say_time(at, offset)} once they're ready."
        end
      return [ headline, post_json(post) ]
    end

    moved = post.scheduled?
    PostComposer.new(post, user: @user).call(status: "scheduled", scheduled_at: at.iso8601)
    [ "#{moved ? 'Moved to' : 'Scheduled for'} #{say_time(post.reload.scheduled_at, offset)}.", post_json(post) ]
  end

  def tool_unschedule_post(args)
    post = find_post(args["post_id"])
    if post.scheduled?
      PostComposer.new(post, user: @user).call(status: "draft")
      [ "Moved back to drafts. It won't go out until it's scheduled again.", post_json(post.reload) ]
    elsif post.draft?
      cancelled = PendingSchedule.cancel!(post)
      [ cancelled ? "It won't schedule itself any more, and stays in drafts." : "It's a draft already and wasn't going to go out. Nothing changed.",
        post_json(post.reload) ]
    else
      raise ToolError, "This post is already out, so it can't go back to drafts. To take it down, archive it from the page in thin.ly."
    end
  end

  # ── Helpers ────────────────────────────────────────────────────────────────

  # The signed-in creator's page, with posts switched on (PostsSwitchedOn).
  def posting_profile
    profile = @user.profile
    return profile if profile&.posts_enabled? && @user.onboarding != "fan"

    raise ToolError, "Posts aren't switched on for this account's page yet."
  end

  def find_post(id)
    posting_profile.posts.includes(:photos, link: :custom_domain).find_by(id: id) or
      raise ToolError, "No post #{id} on this page. Use list_posts or get_calendar to see the ids."
  end

  # => [time, utc_offset] for a time still to come, given with its offset.
  def future_time(value)
    text = value.to_s.strip
    raise ToolError, "Give scheduled_at as #{POST_TIME}." unless POST_TIME_FORMAT.match?(text)

    time = Time.zone.iso8601(text)
    raise ToolError, "scheduled_at has to be in the future. It's #{Time.current.utc.strftime('%Y-%m-%dT%H:%MZ')} now." unless time > Time.current

    [ time, Date._iso8601(text)[:offset].to_i ]
  rescue ArgumentError
    raise ToolError, "Give scheduled_at as #{POST_TIME}."
  end

  # "Thu 3 Dec 2026, 09:00 (UTC-05:00)", in the offset the agent used.
  def say_time(time, offset = 0)
    local = time.getlocal(offset.to_i)
    label = offset.to_i.zero? ? "UTC" : "UTC#{local.strftime('%:z')}"
    "#{local.strftime('%a %-d %b %Y, %H:%M')} (#{label})"
  end

  def time_zone(name)
    return ActiveSupport::TimeZone["UTC"] if name.blank?

    ActiveSupport::TimeZone[name.to_s.strip] or raise ToolError, "Unknown time zone #{name.to_s.inspect}. Use an IANA name such as America/New_York."
  end

  def zone_name(zone) = zone.tzinfo.name == "Etc/UTC" ? "UTC" : zone.tzinfo.name

  # A day (YYYY-MM-DD) in `zone`, from its start (or to its end), or an ISO 8601 time.
  def calendar_edge(value, zone, name, end_of_day: false)
    text = value.to_s.strip
    return nil if text.empty?

    if text.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      date = Date.iso8601(text)
      (end_of_day ? date + 1 : date).in_time_zone(zone)
    else
      zone.iso8601(text)
    end
  rescue ArgumentError, Date::Error
    raise ToolError, "#{name} must be a date (YYYY-MM-DD) or an ISO 8601 time."
  end

  def post_time(post) = post.scheduled? ? post.scheduled_at : post.published_at

  def post_json(post)
    {
      id: post.id,
      status: post.status,
      caption: post.caption,
      scheduled_at: post.scheduled_at&.utc&.iso8601,
      published_at: post.published_at&.utc&.iso8601,
      schedules_itself_at: post.schedule_when_ready_at&.utc&.iso8601,
      url: post.code && post.page_url,
      short_url: post.short_url,
      members_only: post.members_only?,
      pinned: post.pinned?,
      photos: post.photos.map do |photo|
        { id: photo.id, state: PHOTO_STATES.fetch(photo.status, photo.status), alt_text: photo.alt_text,
          problem: photo.status == "failed" ? photo.error : nil }.compact
      end,
      edit_url: "#{@base_url}/posts/#{post.id}/edit"
    }.compact
  end

  def calendar_post_json(post, zone, stats)
    {
      id: post.id,
      status: post.status,
      at: post_time(post).in_time_zone(zone).iso8601,
      caption: post.caption.to_s.truncate(140).presence,
      photos: post.photos_count,
      members_only: post.members_only?,
      url: post.code && post.page_url,
      views: stats&.dig(:views), likes: stats&.dig(:likes), comments: stats&.dig(:comments)
    }.compact
  end

  def brief_from(args)
    {
      goal: args["goal"], budget_cents: (args["budget"].to_f * 100).round, destination_url: normalize_url(args["destination_url"]),
      audience: args["audience"], brand_name: args["brand_name"], offer: args["offer"], days: args["days"],
      currency: args["currency"], site: inspected_site(args)
    }.compact
  end

  # Read the page only when the brief leaves something for it to answer. The
  # account's own thin.ly page is read from its profile, with no fetch.
  def inspected_site(args)
    return nil if args["audience"].present? && args["brand_name"].present? && args["offer"].present?

    url = normalize_url(args["destination_url"])
    site = OwnPage.site(@user, url)
    unless site
      return nil unless RequestThrottle.allow?("inspect:user:#{@user.id}", limit: 12, period: 60)

      site = SiteInspector.call(url)
    end
    site["ok"] ? site.slice("title", "description", "brand", "audience") : nil
  end

  def compact_plan(plan)
    {
      name: plan["name"],
      goal: plan.dig("goal", "label"),
      audience: plan.dig("audience", "label"),
      budget: major(plan.dig("budget", "total_cents")),
      reserve: major(plan.dig("budget", "reserve_cents")),
      currency: plan.dig("budget", "currency"),
      schedule: plan["schedule"],
      channels: plan["channels"].map do |ch|
        { key: ch["key"], name: ch["name"], kind: ch["kind"], budget: major(ch["budget_cents"]),
          daily_budget: major(ch["daily_budget_cents"]), why: ch["why"],
          expected_visitors: ch["forecast"].presence && "#{ch['forecast']['clicks_low']}–#{ch['forecast']['clicks_high']}",
          planning_cost_per_click: ch["benchmark"]["cpc_low_cents"] && "#{major(ch['benchmark']['cpc_low_cents'])}–#{major(ch['benchmark']['cpc_high_cents'])}",
          targeting: ch["targeting"] }.compact
      end,
      forecast: {
        visitors: "#{plan.dig('forecast', 'clicks_low')}–#{plan.dig('forecast', 'clicks_high')}",
        conversions: plan.dig("forecast", "conversions_high") && "#{plan.dig('forecast', 'conversions_low')}–#{plan.dig('forecast', 'conversions_high')} #{plan.dig('forecast', 'conversion_label')}"
      }.compact,
      timeline: plan["timeline"],
      assumptions: plan["assumptions"]
    }
  end

  def find_campaign(id)
    @user.link_campaigns.find_by(id: id) or raise ToolError, "No campaign #{id} on this account. Use list_campaigns to see the ids."
  end

  def find_channel(campaign, reference)
    ref = reference.to_s.strip
    channel = campaign.channels.find { |c| c.key == ref } ||
              campaign.channels.find { |c| c.name.casecmp?(ref) } ||
              campaign.channels.find { |c| c.name.downcase.include?(ref.downcase) }
    channel or raise ToolError, "No channel #{ref.inspect} in this campaign. Channels: #{campaign.channels.map(&:key).join(', ')}."
  end

  def link_json(link)
    { short_url: link.shortened_url, short_code: link.lookup_code, destination: link.original_url, title: link.title,
      state: link.state, clicks: link.clicks_count, campaign_id: link.link_campaign_id, created_at: link.created_at }
  end

  def normalize_url(value)
    url = value.to_s.strip
    url.match?(%r{\Ahttps?://}i) || url.blank? ? url : "https://#{url}"
  end

  def parse_date(value)
    Date.parse(value.to_s) if value.present?
  rescue ArgumentError, TypeError
    raise ToolError, "date must be YYYY-MM-DD."
  end

  def major(cents)
    cents.nil? ? nil : (cents / 100.0).round(2)
  end

  def money(campaign, cents)
    symbol = CampaignPlanner::CURRENCY_SYMBOLS[campaign.currency] || "#{campaign.currency} "
    "#{symbol}#{ActiveSupport::NumberHelper.number_to_rounded(cents / 100.0, precision: (cents % 100).zero? ? 0 : 2, delimiter: ',')}"
  end
end
