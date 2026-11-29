# What each subscription tier unlocks beyond the Stripe-synced counters
# (links, QR codes, pages, campaigns live on the Plan row itself).
#
# Keyed by the plan's name so no Stripe product has to change for a new limit
# to take effect. An active subscription whose name is not listed here (a
# custom or future tier) gets the top tier rather than silently falling back to
# Free.
module PlanEntitlements
  # support_fee_bps is thin.ly's cut of creator Support payments, in basis
  # points (500 = 5%). It falls as the plan grows — the upgrade pays for itself
  # once a creator earns enough.
  #
  # custom_domains: own domains for short links (go.yourbrand.com). Free sees
  # the feature and meets the upgrade at "Add". A domain added on a paid plan
  # keeps resolving after a downgrade — shared links never break — but new
  # links only take it while the plan includes domains.
  # member_tiers: membership tiers a creator can offer at once (CREATOR_PAGES.md
  # §16: Free 1 · Creator 3 · Influencer 10 · Business unlimited). Memberships
  # are on every plan; the fee ladder does the upselling.
  # scheduled_posts: posts waiting to go out at once (the posts calendar).
  # Free keeps 10 waiting, and a slot frees as each goes out; paid plans have
  # no cap (nil). Posting now and drafts are never limited, moving a post
  # that's already waiting doesn't count, and a downgrade leaves posts already
  # scheduled where they are.
  LIMITS = {
    # Free's 30 AI runs are affordable because Free writes on cheaper models (AiModels).
    "free"       => { ai_runs: 30,  pixels: 1,  api_keys: 1,  history_days: 7,   support_fee_bps: 500, custom_domains: 0,  member_tiers: 1,     scheduled_posts: 10 },
    # Paid plans write on Claude Opus 5.5 (about 1.6¢ a run on a typical mix of
    # captions and campaign plans), so a plan used to its limit costs roughly a
    # sixth of its price in AI.
    "creator"    => { ai_runs: 100,   pixels: 3,  api_keys: 3,  history_days: 30,  support_fee_bps: 300, custom_domains: 1,  member_tiers: 3,     scheduled_posts: nil },
    "influencer" => { ai_runs: 300,   pixels: 10, api_keys: 10, history_days: 90,  support_fee_bps: 200, custom_domains: 3,  member_tiers: 10,    scheduled_posts: nil },
    "business"   => { ai_runs: 1_000, pixels: 50, api_keys: 50, history_days: 180, support_fee_bps: 0,   custom_domains: 10, member_tiers: 1_000, scheduled_posts: nil }
  }.freeze

  # Cheapest plan first; the order "the next tier up" is read from.
  TIERS = LIMITS.keys.freeze

  LABELS = { ai_runs: "AI copilot runs this month", pixels: "retargeting pixels", api_keys: "API keys", custom_domains: "own domains",
             member_tiers: "membership tiers", scheduled_posts: "scheduled posts" }.freeze

  module_function

  def tier(user)
    name = user.plan&.name.to_s.downcase
    return name if LIMITS.key?(name)

    user.subscribed? ? "business" : "free"
  end

  def limit(user, feature)
    LIMITS.fetch(tier(user)).fetch(feature)
  end

  def used(user, feature)
    case feature
    when :ai_runs  then user.copilot_runs.this_month.where.not(kind: CopilotRun::FREE_KINDS).count
    when :pixels   then user.tracking_pixels.count
    when :api_keys then user.api_keys.active.count
    when :custom_domains then user.custom_domains.count
    when :member_tiers then user.profile ? user.profile.membership_tiers.active.count : 0
    when :scheduled_posts then user.profile ? user.profile.posts.where(status: "scheduled").count : 0
    else 0
    end
  end

  # The cheapest tier that includes `feature` at all — what an upgrade prompt names.
  def first_tier_with(feature)
    TIERS.find do |name|
      cap = LIMITS.fetch(name).fetch(feature)
      cap.nil? || cap.positive?
    end
  end

  # nil when the plan has no cap on `feature`.
  def remaining(user, feature)
    cap = limit(user, feature)
    cap && [ cap - used(user, feature), 0 ].max
  end

  def allowed?(user, feature)
    cap = limit(user, feature)
    cap.nil? || used(user, feature) < cap
  end

  # Scheduling one more post when the plan's posts waiting to go out are all
  # taken: what the cap is, what's still possible, and what lifts it.
  def scheduling_limit_message(user)
    roomy = TIERS.find { |name| LIMITS.fetch(name).fetch(:scheduled_posts).nil? }
    "#{tier(user).capitalize} schedules up to #{limit(user, :scheduled_posts)} posts at a time, and you have " \
      "#{used(user, :scheduled_posts)} waiting to go out. Post this one now or keep it as a draft, or upgrade to " \
      "#{roomy.capitalize} to schedule as many as you like."
  end

  def upgrade_message(user, feature)
    "You've reached the #{LIMITS.fetch(tier(user)).fetch(feature)} #{LABELS.fetch(feature)} included in the #{tier(user).capitalize} plan. Upgrade to add more."
  end

  # thin.ly's cut of a creator's Support payments, and the first tier above
  # theirs that would lower it.
  #   => { tier: "free", bps: 500, percent: 5.0, next: { tier: "creator", bps: 300, percent: 3.0 } }
  def support_fee(user)
    current = tier(user)
    bps = LIMITS.fetch(current).fetch(:support_fee_bps)
    better = TIERS.drop(TIERS.index(current) + 1).find { |name| LIMITS.fetch(name).fetch(:support_fee_bps) < bps }
    {
      tier: current,
      bps: bps,
      percent: bps / 100.0,
      next: better && { tier: better, bps: LIMITS.fetch(better).fetch(:support_fee_bps), percent: LIMITS.fetch(better).fetch(:support_fee_bps) / 100.0 }
    }
  end

  def summary(user)
    %i[ai_runs pixels api_keys].map do |feature|
      { name: feature, limit: limit(user, feature), used: used(user, feature) }
    end
  end

  # What the customer's paid plan gives that Free does not, in their words —
  # what they would lose if it ended. Only things the product enforces today.
  # Empty on Free.
  def paid_perks(user)
    current = tier(user)
    return [] if current == "free"

    free = LIMITS.fetch("free")
    mine = LIMITS.fetch(current)
    free_links = Plan::DEFAULT_PLAN[:links]
    perks = [ "the verified badge on your page" ]
    links = user.plan&.links.to_i
    perks << "#{links} new links a month (Free has #{free_links})" if links > free_links
    perks << "#{mine[:ai_runs]} AI copy runs a month (Free has #{free[:ai_runs]})" if mine[:ai_runs] > free[:ai_runs]
    perks << "as many scheduled posts as you like (Free has #{free[:scheduled_posts]} at a time)" if mine[:scheduled_posts].nil?
    perks << "#{mine[:pixels]} retargeting pixels (Free has #{free[:pixels]})" if mine[:pixels] > free[:pixels]
    own = user.custom_domains.live.order(default: :desc).first
    perks << "new links on your own domain, #{own.hostname} (Free makes them on thin.ly)" if own && mine[:custom_domains].positive?
    if mine[:support_fee_bps].zero?
      perks << "no fee on supporter payments (Free pays #{percent(free[:support_fee_bps])})"
    elsif mine[:support_fee_bps] < free[:support_fee_bps]
      perks << "a #{percent(mine[:support_fee_bps])} fee on supporter payments (Free pays #{percent(free[:support_fee_bps])})"
    end
    perks
  end

  def percent(bps)
    value = bps / 100.0
    "#{value == value.round ? value.round : value}%"
  end
end
