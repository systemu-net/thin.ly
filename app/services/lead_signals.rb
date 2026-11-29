# Hot leads: free accounts doing the things that come before paying — running
# out of links, getting real traffic, earning from supporters (and paying the
# Free plan's 5% fee on it), launching campaigns. Each comes with the plan that
# fits, why in their own numbers, and a first draft of the note.
#
# Only thin.ly signals count. The users table is shared with LevelCode, whose
# customers also get a default thin.ly account; activity there is not a lead.
module LeadSignals
  CANDIDATE_LIMIT = 2_000
  LISTED_FROM = 25
  FREE_FEE_BPS = PlanEntitlements::LIMITS.fetch("free").fetch(:support_fee_bps)
  # Creator's monthly link allowance (Pricing.tsx); past it, Influencer fits.
  CREATOR_LINKS = 300

  module_function

  def leads(now: Time.current, limit: 25, reps: {})
    users = candidates(now)
    return [] if users.empty?

    ids = users.map(&:id)
    clicks = AccountSignals.click_windows(ids, now: now)
    links_used = links_this_month(users, now)
    support = support_last_30(ids, now)
    campaigns = launched_campaign_budgets(ids)

    rows = users.filter_map do |user|
      assess(user, now: now, clicks: clicks.fetch(user.id, [ 0, 0 ]).first, links_used: links_used[user.id].to_i,
                   support: support[user.id], campaign_budget: campaigns[user.id], reps: reps)
    end
    rows.sort_by { |row| [ -row[:score], row[:user_id] ] }.first(limit)
  end

  def candidates(now)
    paying = Subscription.paying.select(:user_id)
    # Fan accounts never become leads: they signed up to support a creator.
    User.creators.where.not(id: paying)
        .where("users.created_at >= :fresh OR users.last_seen_at >= :active", fresh: now - 120.days, active: now - 30.days)
        .includes(:profile, :plans)
        .order(created_at: :desc)
        .limit(CANDIDATE_LIMIT)
        .to_a
  end

  def assess(user, now:, clicks:, links_used:, support:, campaign_budget:, reps:)
    signals = []
    link_limit = user.plan&.links.to_i
    if link_limit.positive? && links_used >= link_limit
      signals << signal("limit_hit", "Hit the #{link_limit}-link monthly limit", 35)
    elsif link_limit.positive? && links_used >= (link_limit * 0.8)
      signals << signal("limit_near", "Used #{links_used} of #{link_limit} links this month", 25)
    end
    signals << signal("traffic", "#{fmt(clicks)} clicks in 2 weeks", clicks >= 1_000 ? 25 : 15) if clicks >= 100
    if support && support[:fees_cents] >= 300
      signals << signal("support", "Earned #{money(support[:volume_cents])} from supporters, paid #{money(support[:fees_cents])} in fees", 25)
    end
    signals << signal("campaign", "Launched a campaign#{" (#{money(campaign_budget)} budget)" if campaign_budget.to_i.positive?}", 20) if campaign_budget
    return nil if signals.empty?

    ref = SignupAttribution.ref_of(user)
    owner = reps[ref]
    signals << signal("rep", "Came from @#{ref}'s link", 10) if owner
    signals << signal("active", "Active in the last 3 days", 10) if user.last_seen_at && user.last_seen_at >= now - 3.days

    score = signals.sum { |item| item[:points] }
    return nil if score < LISTED_FROM

    pitch = pitch_for(signals.map { |item| item[:code] }, links_used: links_used, link_limit: link_limit,
                                                          support: support, campaign_budget: campaign_budget)
    name = user.profile&.display_name.presence || user.email.to_s.split("@").first
    {
      user_id: user.id,
      email: user.email,
      name: name,
      handle: user.profile&.handle,
      score: score,
      signed_up_at: user.created_at.iso8601,
      last_active_at: user.last_seen_at&.iso8601,
      owner: owner && "@#{ref}",
      signals: signals.map { |item| item.slice(:code, :text) },
      pitch: pitch,
      message: SalesMessages.lead(pitch, name: name)
    }
  end

  # The plan that fits, and why, in the account's own numbers.
  def pitch_for(codes, links_used:, link_limit:, support:, campaign_budget:)
    if support && (best = fee_tier(support[:volume_cents]))
      return {
        plan: best[:tier], interval: "month",
        why: "You earned #{money(support[:volume_cents])} from supporters in the last 30 days and paid #{money(support[:fees_cents])} of it in Free-plan fees.",
        offer: "On #{best[:tier].capitalize} the fee drops to #{best[:percent]}%, which saves about #{money(best[:savings_cents])} a month, more than the plan costs."
      }
    end
    if links_used > CREATOR_LINKS
      return {
        plan: "influencer", interval: "year",
        why: "You made #{links_used} links this month.",
        offer: "Influencer covers 1,000 a month, plus more AI copy and pixels, for #{money(PlanCatalog.price_cents("influencer", "year"))} a year (two months free)."
      }
    end
    if codes.include?("limit_hit") || codes.include?("limit_near")
      return {
        plan: "creator", interval: "year",
        why: "You're at #{links_used} links this month, and your plan stops at #{link_limit}.",
        offer: "Creator gives you 300 a month for #{money(PlanCatalog.price_cents("creator", "month"))}, or #{money(PlanCatalog.price_cents("creator", "year"))} a year with two months free."
      }
    end
    if campaign_budget.to_i >= 30_000
      return {
        plan: "influencer", interval: "month",
        why: "You're putting #{money(campaign_budget)} into a campaign.",
        offer: "Influencer gives you #{PlanEntitlements::LIMITS["influencer"][:ai_runs]} AI copy runs a month and " \
               "#{PlanEntitlements::LIMITS["influencer"][:pixels]} retargeting pixels, so more of that budget comes back."
      }
    end
    {
      plan: "creator", interval: "month",
      why: "Your links are getting real traffic.",
      offer: "Creator adds 30 days of click history, city and device detail and the verified badge for #{money(PlanCatalog.price_cents("creator", "month"))} a month."
    }
  end

  # The cheapest tier whose lower Support fee saves more than it costs.
  def fee_tier(volume_cents)
    PlanCatalog::TIERS.filter_map do |tier|
      bps = PlanEntitlements::LIMITS.fetch(tier).fetch(:support_fee_bps)
      savings = (volume_cents * (FREE_FEE_BPS - bps) / 10_000.0).round
      next unless savings > PlanCatalog.price_cents(tier, "month")

      { tier: tier, percent: bps / 100.0, savings_cents: savings }
    end.first&.then { |tier| tier.merge(percent: format_percent(tier[:percent])) }
  end

  def links_this_month(users, now)
    plan_owner = users.each_with_object({}) { |user, map| map[user.plan.id] = user.id if user.plan }
    return {} if plan_owner.empty?

    ApiRequest.where(plan_id: plan_owner.keys, logable_type: "Link", created_at: (now - 30.days)..now)
              .group(:plan_id).count
              .transform_keys { |plan_id| plan_owner[plan_id] }
  end

  def support_last_30(ids, now)
    scope = Support.paid.where(user_id: ids, paid_at: (now - 30.days)..now)
    volume = scope.group(:user_id).sum(:amount_cents)
    fees = scope.group(:user_id).sum(:platform_fee_cents)
    volume.to_h { |id, cents| [ id, { volume_cents: cents.to_i, fees_cents: fees[id].to_i } ] }
  end

  def launched_campaign_budgets(ids)
    LinkCampaign.where(user_id: ids, default: false).where.not(launched_at: nil).group(:user_id).maximum(:budget_cents)
  end

  def signal(code, text, points)
    { code: code, text: text, points: points }
  end

  def money(cents)
    dollars = cents.to_i / 100.0
    dollars == dollars.round ? "$#{fmt(dollars.round)}" : format("$%.2f", dollars)
  end

  def fmt(number)
    ActiveSupport::NumberHelper.number_to_delimited(number)
  end

  def format_percent(value)
    value == value.round ? value.round : value
  end
end
