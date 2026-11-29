# The planner's domain knowledge: what a customer can be trying to achieve, who
# they can be trying to reach, where a budget can go, and what thin.ly does for
# them along the way.
#
# Everything here is data, deliberately. The planner, the API, the MCP server
# and the UI all read the same tables, so a channel added here appears
# everywhere at once.
#
# About the numbers: cost-per-click and CPM figures are PLANNING RANGES for
# self-serve auction buying, wide on purpose. They exist to size a first
# budget, never to promise a result — the report replaces them with the
# customer's measured cost as soon as real clicks and spend arrive, and every
# surface that shows them says so.
module CampaignCatalog
  # ── Goals ──────────────────────────────────────────────────────────────────
  # conversion_rate: share of visitors who typically complete the goal action on
  # a reasonable page, [low, high]. nil = the goal is the visit itself.
  # conversion_events: the conversion events that count toward the goal; nil =
  #   any event the customer reports.
  # requires: a server feature the goal needs (see .available?).
  # audience: who the plan reaches when neither the brief nor the page says.
  # destination: "own_page" = the wizard sends people to the customer's own
  #   thin.ly page unless they choose another.
  GOALS = {
    # A creator's goal: people who pay them. The conversion is a support or a
    # membership on their thin.ly page, which thin.ly records itself (Support,
    # Membership), so there is nothing to install. The rate is a planning
    # estimate for visitors sent by ads, wide on purpose.
    "supporters" => {
      label: "Supporters",
      tagline: "Turn visitors into people who support you or join",
      metric_label: "supporters",
      conversion_label: "supporters",
      conversion_rate: [ 0.005, 0.02 ],
      conversion_events: %w[support membership].freeze,
      requires: :support_payments,
      audience: "creators",
      destination: "own_page",
      ad_objective: "Traffic",
      cta: "Learn more"
    },
    "awareness" => {
      label: "Brand awareness",
      tagline: "Get the right people to know you exist",
      metric_label: "qualified visitors",
      conversion_label: nil,
      conversion_rate: nil,
      ad_objective: "Awareness or Traffic",
      cta: "Learn more"
    },
    "traffic" => {
      label: "Website traffic",
      tagline: "Bring more of the right people to a page",
      metric_label: "qualified visitors",
      conversion_label: nil,
      conversion_rate: nil,
      ad_objective: "Traffic",
      cta: "Learn more"
    },
    "leads" => {
      label: "Leads",
      tagline: "Collect contacts you can follow up with",
      metric_label: "leads",
      conversion_label: "leads",
      conversion_rate: [ 0.02, 0.06 ],
      ad_objective: "Leads or Traffic",
      cta: "Get started"
    },
    "signups" => {
      label: "Product signups",
      tagline: "Get people to create an account or install",
      metric_label: "signups",
      conversion_label: "signups",
      conversion_rate: [ 0.03, 0.10 ],
      ad_objective: "Conversions or Traffic",
      cta: "Sign up"
    },
    "sales" => {
      label: "Sales",
      tagline: "Sell a product or a plan",
      metric_label: "sales",
      conversion_label: "sales",
      conversion_rate: [ 0.01, 0.035 ],
      ad_objective: "Sales or Conversions",
      cta: "Shop now"
    },
    "event" => {
      label: "Event registrations",
      tagline: "Fill a webinar, meetup or conference",
      metric_label: "registrations",
      conversion_label: "registrations",
      conversion_rate: [ 0.05, 0.15 ],
      ad_objective: "Traffic or Leads",
      cta: "Register"
    },
    "launch" => {
      label: "Product launch",
      tagline: "Make noise around something new",
      metric_label: "qualified visitors",
      conversion_label: "signups",
      conversion_rate: [ 0.03, 0.08 ],
      ad_objective: "Traffic",
      cta: "Try it"
    }
  }.freeze

  # ── Audiences ──────────────────────────────────────────────────────────────
  AUDIENCES = {
    "developers" => {
      label: "Developers & technical people",
      hint: "Engineers, makers, DevOps, data and security people"
    },
    "b2b" => {
      label: "Business buyers (B2B)",
      hint: "Founders, managers and decision makers at companies"
    },
    "consumers" => {
      label: "Consumers (B2C)",
      hint: "A broad everyday audience"
    },
    "ecommerce" => {
      label: "Online shoppers",
      hint: "People who buy physical or digital products online"
    },
    "local" => {
      label: "Local customers",
      hint: "People near a shop, venue or service area"
    },
    "creators" => {
      label: "Fans & communities",
      hint: "Followers, hobbyists and niche communities"
    }
  }.freeze

  DEFAULT_AUDIENCE = "consumers".freeze

  # ── Channels ───────────────────────────────────────────────────────────────
  # kind:    paid (budget buys clicks) | owned | earned | offline (cost nothing
  #          to distribute; budget is optional)
  # fit:     how well the channel reaches each audience, 0..1
  # goals:   multiplier per goal (missing = 1.0)
  # cpc/cpm: planning ranges in cents, [low, high]
  # floor:   the smallest budget that buys enough clicks to learn anything
  CHANNELS = {
    "meta_ads" => {
      name: "Meta Ads",
      detail: "Facebook & Instagram",
      kind: "paid",
      utm_source: "meta", utm_medium: "paid_social",
      cpc: [ 50, 220 ], cpm: [ 600, 1500 ], floor: 5_000,
      launch_url: "https://adsmanager.facebook.com/adsmanager/manage/campaigns",
      fit: { "developers" => 0.3, "b2b" => 0.45, "consumers" => 0.95, "ecommerce" => 0.95, "local" => 0.9, "creators" => 0.8 },
      goals: { "awareness" => 1.1, "traffic" => 1.1, "sales" => 1.15, "event" => 1.1, "leads" => 1.0, "supporters" => 1.1 },
      limits: { headline: 40, body: 125 },
      placement: "Feed and Stories"
    },
    "google_search" => {
      name: "Google Search Ads",
      detail: "People already searching for it",
      kind: "paid",
      utm_source: "google", utm_medium: "cpc",
      cpc: [ 100, 480 ], cpm: nil, floor: 10_000,
      launch_url: "https://ads.google.com/aw/campaigns/new",
      fit: { "developers" => 0.6, "b2b" => 0.8, "consumers" => 0.55, "ecommerce" => 0.85, "local" => 0.95, "creators" => 0.3 },
      goals: { "awareness" => 0.6, "traffic" => 0.9, "leads" => 1.2, "sales" => 1.25, "signups" => 1.15, "event" => 0.8, "launch" => 0.6,
               "supporters" => 0.5 },
      limits: { headline: 30, body: 90 },
      placement: "Search results"
    },
    "linkedin_ads" => {
      name: "LinkedIn Ads",
      detail: "Target by job title and company",
      kind: "paid",
      utm_source: "linkedin", utm_medium: "paid_social",
      cpc: [ 450, 1300 ], cpm: [ 3000, 7500 ], floor: 15_000,
      launch_url: "https://www.linkedin.com/campaignmanager/accounts",
      fit: { "developers" => 0.45, "b2b" => 0.95, "consumers" => 0.05, "ecommerce" => 0.1, "local" => 0.15, "creators" => 0.1 },
      goals: { "awareness" => 0.9, "traffic" => 0.7, "leads" => 1.2, "sales" => 0.8, "signups" => 0.9, "supporters" => 0.4 },
      limits: { headline: 70, body: 150 },
      placement: "Sponsored content in the feed"
    },
    "reddit_ads" => {
      name: "Reddit Ads",
      detail: "Target by community",
      kind: "paid",
      utm_source: "reddit", utm_medium: "paid_social",
      cpc: [ 40, 190 ], cpm: [ 300, 950 ], floor: 5_000,
      launch_url: "https://ads.reddit.com/",
      fit: { "developers" => 0.9, "b2b" => 0.4, "consumers" => 0.4, "ecommerce" => 0.3, "local" => 0.1, "creators" => 0.45 },
      goals: { "awareness" => 1.1, "traffic" => 1.1, "leads" => 0.8, "launch" => 1.1 },
      limits: { headline: 300, body: 0 },
      placement: "Promoted posts in chosen communities"
    },
    "x_ads" => {
      name: "X Ads",
      detail: "Target by follower lookalikes and keywords",
      kind: "paid",
      utm_source: "x", utm_medium: "paid_social",
      cpc: [ 40, 210 ], cpm: [ 300, 950 ], floor: 5_000,
      launch_url: "https://ads.x.com/",
      fit: { "developers" => 0.75, "b2b" => 0.45, "consumers" => 0.35, "ecommerce" => 0.25, "local" => 0.1, "creators" => 0.6 },
      goals: { "awareness" => 1.05, "launch" => 1.15, "signups" => 0.95 },
      limits: { headline: 70, body: 280 },
      placement: "Promoted posts in the timeline"
    },
    "tiktok_ads" => {
      name: "TikTok Ads",
      detail: "Short video, broad reach",
      kind: "paid",
      utm_source: "tiktok", utm_medium: "paid_social",
      cpc: [ 25, 120 ], cpm: [ 300, 1000 ], floor: 10_000,
      launch_url: "https://ads.tiktok.com/i18n/dashboard",
      fit: { "developers" => 0.2, "b2b" => 0.15, "consumers" => 0.85, "ecommerce" => 0.75, "local" => 0.4, "creators" => 0.8 },
      goals: { "awareness" => 1.15, "leads" => 0.6, "sales" => 0.9 },
      limits: { headline: 0, body: 100 },
      placement: "In-feed video"
    },
    "newsletter" => {
      name: "Newsletter sponsorship",
      detail: "A paid slot in a newsletter your audience already reads",
      kind: "paid",
      utm_source: "newsletter", utm_medium: "sponsorship",
      cpc: [ 150, 520 ], cpm: [ 2500, 8000 ], floor: 10_000,
      launch_url: nil,
      fit: { "developers" => 0.85, "b2b" => 0.7, "consumers" => 0.3, "ecommerce" => 0.35, "local" => 0.2, "creators" => 0.5 },
      goals: { "leads" => 1.1, "signups" => 1.1, "launch" => 1.15, "sales" => 0.9 },
      limits: { headline: 60, body: 300 },
      placement: "Sponsor block"
    },
    "creator" => {
      name: "Creator shout-out",
      detail: "A paid mention from someone your audience trusts",
      kind: "paid",
      utm_source: "creator", utm_medium: "influencer",
      cpc: [ 80, 420 ], cpm: nil, floor: 10_000,
      launch_url: nil,
      fit: { "developers" => 0.6, "b2b" => 0.3, "consumers" => 0.7, "ecommerce" => 0.7, "local" => 0.45, "creators" => 0.75 },
      goals: { "awareness" => 1.1, "launch" => 1.1, "leads" => 0.8, "supporters" => 1.2 },
      limits: { headline: 60, body: 220 },
      placement: "Post, story or video mention"
    },
    "organic_social" => {
      name: "Your social posts",
      detail: "Posts from your own accounts",
      kind: "owned",
      utm_source: "social", utm_medium: "organic",
      cpc: nil, cpm: nil, floor: 0,
      launch_url: nil,
      fit: { "developers" => 0.7, "b2b" => 0.7, "consumers" => 0.7, "ecommerce" => 0.7, "local" => 0.7, "creators" => 0.9 },
      goals: {},
      limits: { headline: 0, body: 280 },
      placement: "Your profiles"
    },
    "communities" => {
      name: "Communities & forums",
      detail: "Show up where your audience already talks",
      kind: "earned",
      utm_source: "community", utm_medium: "referral",
      cpc: nil, cpm: nil, floor: 0,
      launch_url: nil,
      fit: { "developers" => 0.9, "b2b" => 0.6, "consumers" => 0.3, "ecommerce" => 0.2, "local" => 0.3, "creators" => 0.8 },
      goals: { "launch" => 1.2, "sales" => 0.7 },
      limits: { headline: 80, body: 400 },
      placement: "Threads, show-and-tell posts, replies"
    },
    "email" => {
      name: "Email to your list",
      detail: "The people who already said yes",
      kind: "owned",
      utm_source: "email", utm_medium: "email",
      cpc: nil, cpm: nil, floor: 0,
      launch_url: nil,
      fit: { "developers" => 0.6, "b2b" => 0.75, "consumers" => 0.6, "ecommerce" => 0.85, "local" => 0.6, "creators" => 0.7 },
      goals: { "awareness" => 0.6, "sales" => 1.2, "event" => 1.2, "launch" => 1.2, "signups" => 1.1, "supporters" => 1.3 },
      limits: { headline: 50, body: 400 },
      placement: "Broadcast or newsletter"
    },
    "qr_offline" => {
      name: "QR codes in the real world",
      detail: "Print, packaging, posters and events",
      kind: "offline",
      utm_source: "qr", utm_medium: "offline",
      cpc: nil, cpm: nil, floor: 0,
      launch_url: nil,
      fit: { "developers" => 0.2, "b2b" => 0.35, "consumers" => 0.5, "ecommerce" => 0.5, "local" => 0.95, "creators" => 0.4 },
      goals: { "event" => 1.3, "awareness" => 1.0, "leads" => 0.8 },
      limits: { headline: 40, body: 80 },
      placement: "Anything you can print"
    }
  }.freeze

  # Where to point each platform's targeting, per audience. Suggestions for the
  # launch kit — the customer adapts them to their niche.
  TARGETING = {
    "meta_ads" => {
      "consumers" => [ "Interests close to your product", "Lookalike of your customer list (1%)", "Ages and locations you can actually serve" ],
      "ecommerce" => [ "Advantage+ audience with your best customers as a seed", "Engaged shoppers", "Exclude existing purchasers" ],
      "local" => [ "Radius around your address", "People living in this location", "Ages you serve" ],
      "default" => [ "Interests close to your product", "Lookalike of your customer list (1%)" ]
    },
    "google_search" => {
      "developers" => [ "Problem keywords in exact match (the error, the task)", "Competitor names + “alternative”", "Negative: jobs, salary, course" ],
      "local" => [ "“near me” and city-name keywords", "Location: your service area only", "Call and location extensions on" ],
      "default" => [ "Exact-match keywords for the problem you solve", "Competitor names + “alternative”", "Negative keywords: free, jobs, course" ]
    },
    "linkedin_ads" => {
      "developers" => [ "Job function: Engineering, IT", "Skills that match your stack", "Company size where you sell" ],
      "default" => [ "Job titles of the person who decides", "Seniority: Manager and above", "Company size and industries you sell to" ]
    },
    "reddit_ads" => {
      "developers" => [ "r/programming, r/webdev, r/devops", "Communities for your language or stack", "Interest: Technology & Computing" ],
      "b2b" => [ "r/startups, r/Entrepreneur, r/SaaS", "r/smallbusiness", "Communities for your buyer's profession" ],
      "default" => [ "3–6 communities about the problem you solve", "Interest groups that match your niche" ]
    },
    "x_ads" => {
      "developers" => [ "Follower lookalikes of well-known voices in your stack", "Keywords: your category and competitors" ],
      "default" => [ "Follower lookalikes of accounts your audience follows", "Keywords: your category and competitors" ]
    },
    "tiktok_ads" => {
      "default" => [ "Broad targeting with interest categories", "Let the algorithm learn for 3 days before editing" ]
    },
    "newsletter" => {
      "developers" => [ "Developer newsletters for your stack or role", "Ask for their last 3 sponsor click counts before you pay" ],
      "default" => [ "Newsletters your customers already read", "Ask for their last 3 sponsor click counts before you pay" ]
    },
    "creator" => {
      "default" => [ "Creators whose audience is your buyer, not just large", "Agree a fixed price and one tracked link per creator" ]
    },
    "organic_social" => {
      "default" => [ "Post 3 times across the campaign, not once", "Pin the best performer" ]
    },
    "communities" => {
      "developers" => [ "Show HN / relevant subreddits / Discord and Slack groups", "Lead with what you built and why, not the pitch" ],
      "default" => [ "Groups and forums where the problem is discussed", "Answer questions first; link only where it helps" ]
    },
    "email" => {
      "default" => [ "Your full list, then a resend to non-openers 3 days later", "One link, one ask" ]
    },
    "qr_offline" => {
      "default" => [ "Counter cards, receipts, packaging, posters", "One QR code per placement so you can compare them" ]
    }
  }.freeze

  # ── The fleet ──────────────────────────────────────────────────────────────
  # What thin.ly does inside a campaign. `when` decides whether a service is
  # switched on for a given plan (see CampaignPlanner#services).
  SERVICES = [
    { key: "strategy",    name: "Campaign strategist",
      summary: "Reads your page, picks the channels that reach your audience and splits the budget between them." },
    { key: "links",       name: "Tracked links",
      summary: "One short link per placement with attribution already attached, so every visit has a known source." },
    { key: "creative",    name: "Ad copy studio",
      summary: "Headlines, body copy and calls to action written to each platform's character limits." },
    { key: "launch_kit",  name: "Launch kits",
      summary: "Step-by-step setup per platform: objective, targeting, daily budget and exactly what to paste where." },
    { key: "shield",      name: "Click quality shield",
      summary: "Bots, crawlers and link scanners are filtered out of your numbers, and destinations are checked against Google Safe Browsing." },
    { key: "conversions", name: "Conversion tracking",
      summary: "One snippet on your site ties signups and sales back to the exact link that earned them." },
    { key: "pixels",      name: "Retargeting audiences",
      summary: "Add everyone who clicks to your Meta, Google, LinkedIn, TikTok or X audience — even on pages you don't own." },
    { key: "qr",          name: "QR codes",
      summary: "Every tracked link gets a QR code for print, packaging and events." },
    # The key stays "landing" so plans saved before 2026-11-28 still match it;
    # campaigns now send people to the customer's own thin.ly page.
    { key: "landing",     name: "Your thin.ly page",
      summary: "No page of your own to send people to? Use your thin.ly page: visitors can follow, support or join, and every visit is counted." },
    { key: "pacing",      name: "Budget pacing & verdicts",
      summary: "Daily pacing against your budget and a plain verdict per channel: working, watch or cut." },
    { key: "automation",  name: "API & MCP server",
      summary: "Your own tools and AI agents can plan campaigns, create links and read results." }
  ].freeze

  # Consent-regulated regions for marketing pixels (EEA + UK + CH).
  CONSENT_REGIONS = %w[
    AT BE BG HR CY CZ DK EE FI FR DE GR HU IE IT LV LT LU MT NL PL PT RO SK SI ES SE
    IS LI NO GB CH
  ].freeze

  module_function

  # Every goal, offered or not: a campaign keeps its goal's labels even after
  # the feature behind it is switched off.
  def goal(key) = GOALS[key.to_s]
  def audience(key) = AUDIENCES[key.to_s]
  def channel(key) = CHANNELS[key.to_s]

  # Can a new campaign be planned with this goal on this server? Supporters
  # needs thin.ly Support: without it no page can take a payment to count.
  def available?(key)
    meta = GOALS[key.to_s] or return false

    case meta[:requires]
    when nil then true
    when :support_payments then SupportPayments.enabled?
    else false
    end
  end

  # The goals a customer (or an agent) is offered right now, in catalog order.
  def available_goal_keys
    GOALS.keys.select { |key| available?(key) }
  end

  # The conversion events that count toward a goal; nil means every event.
  def conversion_events(key)
    goal(key)&.dig(:conversion_events)
  end

  def paid_channel_keys
    CHANNELS.select { |_k, c| c[:kind] == "paid" }.keys
  end

  def free_channel_keys
    CHANNELS.reject { |_k, c| c[:kind] == "paid" }.keys
  end

  def targeting_for(channel_key, audience_key)
    table = TARGETING[channel_key.to_s] || {}
    table[audience_key.to_s] || table["default"] || []
  end

  # How well a channel suits this audience and goal, 0..~1.3.
  def fit(channel_key, audience_key, goal_key)
    ch = CHANNELS[channel_key.to_s] or return 0.0
    base = ch[:fit][audience_key.to_s] || ch[:fit][DEFAULT_AUDIENCE] || 0.0
    (base * (ch[:goals][goal_key.to_s] || 1.0)).round(3)
  end

  # Public, serialisable view for the wizard and the API. Lists only the goals
  # this server can plan.
  def as_json(*)
    {
      goals: available_goal_keys.map do |key|
        g = GOALS.fetch(key)
        { key: key, label: g[:label], tagline: g[:tagline], metric_label: g[:metric_label], destination: g[:destination] }.compact
      end,
      audiences: AUDIENCES.map { |key, a| { key: key, label: a[:label], hint: a[:hint] } },
      channels: CHANNELS.map do |key, c|
        { key: key, name: c[:name], detail: c[:detail], kind: c[:kind], min_budget_cents: c[:floor] }
      end,
      services: SERVICES
    }
  end
end
