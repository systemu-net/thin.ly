# The command-centre view of one campaign: where the money went, what it
# brought back, whether each channel is earning its place, and what to do next.
#
# Three ideas run through it:
#   * Visitors are real people. Bots, crawlers and preview fetchers are counted
#     separately and never enter a cost figure.
#   * Cost uses what was actually spent when the customer has logged it, and an
#     estimate from the daily budget when they have not — always labelled, so
#     the dashboard is useful on day one without data entry.
#   * Every number ends in a judgement ("working", "watch", "cut") and every
#     judgement ends in an action.
class CampaignReport
  LEARNING_VISITORS = 15
  TIMELINE_MAX_DAYS = 90
  HUMAN = [ false, nil ].freeze

  def self.call(campaign, now: Time.current) = new(campaign, now: now).call

  # What a live paid channel has probably spent so far, from its daily budget.
  # Used only until the customer logs real spend for that channel.
  def self.estimated_spend(channel, campaign, today)
    return 0 unless channel.paid? && channel.started? && channel.launched_at && channel.budget_cents.positive?

    total_days = [ campaign.days || CampaignPlanner::DEFAULT_DAYS, 1 ].max
    last = channel.live? ? today : channel.updated_at.to_date
    last = [ last, campaign.ends_on ].compact.min
    live_days = [ (last - channel.launched_at.to_date).to_i + 1, 0 ].max
    [ (channel.budget_cents.to_f / total_days * live_days).round, channel.budget_cents ].min
  end

  # Lightweight figures for a list of campaigns (the hub), in a fixed number of
  # queries regardless of how many campaigns there are.
  def self.cards(campaigns, now: Time.current)
    ids = campaigns.map(&:id)
    return {} if ids.empty?

    today = now.to_date
    visitors = Click.joins(:link).where(links: { link_campaign_id: ids }, is_bot: HUMAN).group("links.link_campaign_id").count
    conversions = goal_conversion_counts(campaigns)
    logged = CampaignSpend.where(link_campaign_id: ids).group(:campaign_channel_id).sum(:amount_cents)
    channels = CampaignChannel.where(link_campaign_id: ids).group_by(&:link_campaign_id)

    campaigns.to_h do |campaign|
      rows = channels[campaign.id] || []
      estimated = false
      spend = rows.sum do |channel|
        if logged.key?(channel.id)
          logged[channel.id]
        else
          guess = estimated_spend(channel, campaign, today)
          estimated ||= guess.positive?
          guess
        end
      end
      [ campaign.id, {
        visitors: visitors[campaign.id].to_i,
        conversions: conversions[campaign.id].to_i,
        spend_cents: spend,
        spend_estimated: estimated,
        channels_total: rows.size,
        channels_live: rows.count(&:live?)
      } ]
    end
  end

  # { campaign_id => conversions that count toward its goal }: one query per
  # kind of goal (any event, or only supports and memberships).
  def self.goal_conversion_counts(campaigns)
    campaigns.group_by { |c| CampaignCatalog.conversion_events(c.goal) }.each_with_object({}) do |(events, group), counts|
      scope = Conversion.where(link_campaign_id: group.map(&:id))
      scope = scope.where(event_name: events) if events
      counts.merge!(scope.group(:link_campaign_id).count)
    end
  end

  def initialize(campaign, now: Time.current)
    @campaign = campaign
    @now = now
    @today = now.to_date
  end

  def call
    rows = channel_rows
    totals = totals_for(rows)
    pacing = pacing_for(totals, rows)
    {
      generated_at: @now.iso8601,
      campaign: campaign_block,
      totals: totals,
      pacing: pacing,
      goal_progress: goal_progress(totals),
      channels: rows,
      timeline: timeline,
      breakdowns: breakdowns,
      insights: insights(rows, totals, pacing),
      plan: plan_block(rows),
      tracking: tracking_block(totals),
      spends: spend_entries
    }
  end

  private

  attr_reader :campaign

  # ── Loading ────────────────────────────────────────────────────────────────

  def links = @links ||= campaign.links.order(:id).to_a
  def link_ids = @link_ids ||= links.map(&:id)
  def channels = @channels ||= campaign.channels.to_a

  def clicks = Click.where(link_id: link_ids)

  # { link_id => { human: n, bot: n } }
  def click_counts
    @click_counts ||= clicks.group(:link_id, :is_bot).count.each_with_object(Hash.new { |h, k| h[k] = { human: 0, bot: 0 } }) do |((link_id, bot), count), acc|
      acc[link_id][bot ? :bot : :human] += count
    end
  end

  def qr_counts = @qr_counts ||= clicks.where(source: "qr").group(:link_id).count
  def recent_humans = @recent_humans ||= clicks.where(is_bot: HUMAN).where(created_at: (@now - 24.hours)..).group(:link_id).count
  def conversion_counts = @conversion_counts ||= goal_conversions.group(:link_id).count
  def conversion_values = @conversion_values ||= goal_conversions.group(:link_id).sum(:value_cents)

  # The conversions that count toward the goal. A Supporters campaign counts
  # supports and memberships only; every other goal counts whatever the
  # customer reports.
  def goal_conversions
    scope = Conversion.where(link_id: link_ids)
    events = CampaignCatalog.conversion_events(campaign.goal)
    events ? scope.where(event_name: events) : scope
  end

  def supporters_goal? = CampaignCatalog.conversion_events(campaign.goal).present?

  # Supporters sent to the customer's own thin.ly page are counted there by
  # thin.ly itself: nothing to install.
  def counted_on_own_page?
    return @counted_on_own_page if defined?(@counted_on_own_page)

    @counted_on_own_page = supporters_goal? && OwnPage.own?(campaign.user, campaign.destination_url)
  end
  def logged_spend = @logged_spend ||= campaign.spends.group(:campaign_channel_id).sum(:amount_cents)
  def qr_images = @qr_images ||= QrCode.where(link_id: link_ids).index_by(&:link_id)

  # ── Campaign ───────────────────────────────────────────────────────────────

  def start_date = campaign.starts_on || campaign.created_at.to_date
  def end_date = campaign.ends_on || (start_date + (CampaignPlanner::DEFAULT_DAYS - 1))
  def total_days = [ (end_date - start_date).to_i + 1, 1 ].max
  def days_elapsed = ((@today - start_date).to_i + 1).clamp(0, total_days)
  def days_left = [ (end_date - @today).to_i, 0 ].max

  def campaign_block
    goal = CampaignCatalog.goal(campaign.goal)
    {
      id: campaign.id,
      name: campaign.name,
      state: campaign.state,
      guided: campaign.guided?,
      goal: campaign.goal,
      goal_label: goal&.dig(:label),
      conversion_label: goal&.dig(:conversion_label),
      audience: campaign.audience,
      audience_label: CampaignCatalog.audience(campaign.audience)&.dig(:label),
      audience_notes: campaign.audience_notes,
      brand_name: campaign.brand_name,
      offer: campaign.offer,
      destination_url: campaign.destination_url,
      accent_color: campaign.accent_color,
      currency: campaign.currency,
      budget_cents: campaign.budget_cents,
      starts_on: start_date.iso8601,
      ends_on: end_date.iso8601,
      days: total_days,
      days_elapsed: days_elapsed,
      days_left: days_left,
      launched_at: campaign.launched_at&.iso8601,
      track_conversions: campaign.track_conversions,
      summary: campaign.plan["summary"].presence || campaign.description,
      created_at: campaign.created_at.iso8601
    }
  end

  # ── Channels ───────────────────────────────────────────────────────────────

  def channel_rows
    by_channel = links.group_by(&:campaign_channel_id)
    rows = channels.map { |channel| channel_row(channel, by_channel[channel.id] || []) }

    orphans = by_channel[nil] || []
    rows << unassigned_row(orphans) if orphans.any?

    apply_verdicts(rows)
    rows
  end

  def channel_row(channel, channel_links)
    meta = CampaignCatalog.channel(channel.key) || {}
    metrics = link_metrics(channel_links)
    spend, source =
      if logged_spend.key?(channel.id)
        [ logged_spend[channel.id], "logged" ]
      else
        guess = self.class.estimated_spend(channel, campaign, @today)
        [ guess, guess.positive? ? "estimated" : "none" ]
      end

    {
      id: channel.id,
      key: channel.key,
      name: channel.name,
      detail: meta[:detail],
      kind: channel.kind,
      status: channel.status,
      position: channel.position,
      budget_cents: channel.budget_cents,
      daily_budget_cents: (channel.budget_cents.to_f / total_days).round,
      spend_cents: spend,
      spend_source: source,
      remaining_cents: [ channel.budget_cents - spend, 0 ].max,
      benchmark: channel.benchmark,
      forecast: channel.forecast,
      launched_at: channel.launched_at&.iso8601,
      launch_url: channel.launch_url,
      placement: meta[:placement],
      rationale: channel.rationale,
      targeting: channel.targeting,
      creative: channel.creative,
      checklist: channel.checklist,
      checklist_done: channel.checklist_done_count,
      checklist_total: Array(channel.checklist).size,
      utm: { source: channel.utm_source, medium: channel.utm_medium },
      links: channel_links.map { |link| link_row(link) }
    }.merge(metrics).merge(rates(metrics, spend))
  end

  def unassigned_row(orphans)
    metrics = link_metrics(orphans)
    {
      id: nil, key: "unassigned", name: "Other links", detail: "In this campaign but not assigned to a channel",
      kind: "owned", status: "live", position: 999, budget_cents: 0, daily_budget_cents: 0, spend_cents: 0,
      spend_source: "none", remaining_cents: 0, benchmark: {}, forecast: {}, launched_at: nil, launch_url: nil,
      placement: nil, rationale: nil, targeting: [], creative: {}, checklist: [], checklist_done: 0,
      checklist_total: 0, utm: {}, links: orphans.map { |link| link_row(link) }
    }.merge(metrics).merge(rates(metrics, 0))
  end

  def link_metrics(channel_links)
    ids = channel_links.map(&:id)
    visitors = ids.sum { |id| click_counts[id][:human] }
    bots = ids.sum { |id| click_counts[id][:bot] }
    {
      clicks: visitors + bots,
      visitors: visitors,
      bots: bots,
      qr_scans: ids.sum { |id| qr_counts[id].to_i },
      visitors_24h: ids.sum { |id| recent_humans[id].to_i },
      conversions: ids.sum { |id| conversion_counts[id].to_i },
      conversion_value_cents: ids.sum { |id| conversion_values[id].to_i }
    }
  end

  def rates(metrics, spend)
    visitors = metrics[:visitors]
    {
      cost_per_visitor_cents: spend.positive? && visitors.positive? ? (spend.to_f / visitors).round : nil,
      cost_per_conversion_cents: spend.positive? && metrics[:conversions].positive? ? (spend.to_f / metrics[:conversions]).round : nil,
      conversion_rate: visitors.positive? ? (metrics[:conversions].to_f / visitors).round(4) : nil,
      bot_share: metrics[:clicks].positive? ? (metrics[:bots].to_f / metrics[:clicks]).round(3) : nil
    }
  end

  def link_row(link)
    counts = click_counts[link.id]
    {
      id: link.id,
      lookup_code: link.lookup_code,
      short_url: link.shortened_url,
      original_url: link.original_url,
      title: link.title,
      variant: link.variant,
      state: link.state,
      is_safe: link.is_safe,
      clicks: counts[:human] + counts[:bot],
      visitors: counts[:human],
      bots: counts[:bot],
      qr_scans: qr_counts[link.id].to_i,
      conversions: conversion_counts[link.id].to_i,
      qr_image_url: qr_images[link.id]&.image&.url
    }
  end

  # ── Verdicts ───────────────────────────────────────────────────────────────

  def apply_verdicts(rows)
    paid = rows.select { |r| r[:id] && r[:kind] == "paid" }
    best_cost_per_conversion =
      if compare_on_conversions?(paid)
        paid.select { |r| r[:conversions] >= MIN_CONVERSIONS_TO_COMPARE }.filter_map { |r| r[:cost_per_conversion_cents] }.min
      end

    rows.each { |row| row[:verdict] = verdict(row, best_cost_per_conversion) }
  end

  def verdict(row, best_cost_per_conversion = nil)
    return { key: "not_started", label: "Not launched", reason: "Publish it with the tracked link, then mark it live." } if row[:status] == "planned"
    return { key: "skipped", label: "Skipped", reason: "You chose not to run this channel." } if row[:status] == "skipped"
    return free_verdict(row) unless row[:kind] == "paid"

    conversion_verdict(row, best_cost_per_conversion) || paid_verdict(row)
  end

  # Once channels can be compared on what the campaign is actually for, that
  # comparison outranks cost per visitor: an expensive click that converts is a
  # better buy than a cheap one that does not.
  def conversion_verdict(row, best)
    return nil unless best && row[:conversions] >= MIN_CONVERSIONS_TO_COMPARE && row[:cost_per_conversion_cents]

    cost = row[:cost_per_conversion_cents]
    noun = conversion_noun
    if cost <= best * 1.25
      { key: "working", label: "Working", reason: "#{money(cost)} per #{noun} — #{cost == best ? 'the cheapest' : 'among the cheapest'} in this campaign." }
    elsif cost <= best * 2.5
      { key: "watch", label: "Watch", reason: "#{money(cost)} per #{noun} — #{(cost.to_f / best).round(1)}× your best channel." }
    else
      { key: "cut", label: "Cut", reason: "#{money(cost)} per #{noun} — #{(cost.to_f / best).round(1)}× your best channel. The money works harder elsewhere." }
    end
  end

  def free_verdict(row)
    if row[:visitors].positive?
      { key: "working", label: "Working", reason: "#{count(row[:visitors], 'visitor')} at no media cost." }
    else
      { key: "learning", label: "Quiet", reason: "Live, but no visitors yet." }
    end
  end

  def paid_verdict(row)
    spend = row[:spend_cents]
    visitors = row[:visitors]
    budget = row[:budget_cents]

    if visitors.zero?
      if budget.positive? && spend >= budget * 0.25
        return { key: "cut", label: "Cut", reason: "#{money(spend)} spent and no real visitors. Check the ad uses the tracked link; if it does, stop it." }
      end
      return { key: "learning", label: "Learning", reason: "Waiting for the first visitors." }
    end

    if visitors < LEARNING_VISITORS && (budget.zero? || spend < budget * 0.3)
      return { key: "learning", label: "Learning", reason: "#{count(visitors, 'visitor')} so far — too few to judge." }
    end

    cost = row[:cost_per_visitor_cents]
    return { key: "learning", label: "Learning", reason: "Log what you have spent to get a verdict." } unless cost

    low = row[:benchmark]["cpc_low_cents"]
    high = row[:benchmark]["cpc_high_cents"]
    return { key: "working", label: "Working", reason: "#{money(cost)} per real visitor." } unless low && high

    mid = (low + high) / 2.0
    if cost <= mid
      { key: "working", label: "Working", reason: "#{money(cost)} per real visitor — in the better half of the #{money(low)}–#{money(high)} planning range." }
    elsif cost <= high * 1.25
      { key: "watch", label: "Watch", reason: "#{money(cost)} per real visitor — at the expensive end of the #{money(low)}–#{money(high)} planning range." }
    else
      { key: "cut", label: "Cut", reason: "#{money(cost)} per real visitor — well above the #{money(low)}–#{money(high)} planning range." }
    end
  end

  # ── Totals, pacing, goal ───────────────────────────────────────────────────

  def totals_for(rows)
    sum = ->(key) { rows.sum { |r| r[key].to_i } }
    spend = sum.call(:spend_cents)
    visitors = sum.call(:visitors)
    conversions = sum.call(:conversions)
    value = sum.call(:conversion_value_cents)
    click_total = sum.call(:clicks)
    sources = rows.map { |r| r[:spend_source] }.uniq - [ "none" ]

    {
      clicks: click_total,
      visitors: visitors,
      bots: sum.call(:bots),
      unique_visitors: visitors.positive? ? clicks.where(is_bot: HUMAN).distinct.count(:ip_address) : 0,
      qr_scans: sum.call(:qr_scans),
      visitors_24h: sum.call(:visitors_24h),
      conversions: conversions,
      conversion_value_cents: value,
      budget_cents: campaign.budget_cents,
      allocated_cents: channels.sum(&:budget_cents),
      reserve_cents: [ campaign.budget_cents - channels.sum(&:budget_cents), 0 ].max,
      spend_cents: spend,
      spend_source: sources.size > 1 ? "mixed" : (sources.first || "none"),
      remaining_cents: [ campaign.budget_cents - spend, 0 ].max,
      cost_per_visitor_cents: spend.positive? && visitors.positive? ? (spend.to_f / visitors).round : nil,
      cost_per_conversion_cents: spend.positive? && conversions.positive? ? (spend.to_f / conversions).round : nil,
      conversion_rate: visitors.positive? ? (conversions.to_f / visitors).round(4) : nil,
      bot_share: click_total.positive? ? (sum.call(:bots).to_f / click_total).round(3) : nil,
      return_on_spend: spend.positive? && value.positive? ? (value.to_f / spend).round(2) : nil
    }
  end

  def pacing_for(totals, rows)
    budget = campaign.budget_cents
    time_pct = (days_elapsed.to_f / total_days).round(3)
    spend_pct = budget.positive? ? (totals[:spend_cents].to_f / budget).round(3) : 0.0
    started = rows.any? { |r| r[:id] && %w[live paused completed].include?(r[:status]) }

    status, message =
      if @today > end_date
        [ "finished", "The campaign window has closed." ]
      elsif !started
        [ "not_started", "Nothing is live yet. The clock starts when you launch your first channel." ]
      elsif budget.zero?
        [ "on_track", "This campaign runs on free channels." ]
      elsif spend_pct > time_pct + 0.15
        [ "ahead", "You have spent #{pct(spend_pct)} of the budget with #{pct(time_pct)} of the time gone. At this pace the money runs out early." ]
      elsif spend_pct < time_pct - 0.2
        [ "behind", "#{pct(time_pct)} of the time has gone but only #{pct(spend_pct)} of the budget is spent. Either a channel is not delivering or it is not live." ]
      else
        [ "on_track", "Spend is tracking the calendar: #{pct(spend_pct)} of the budget, #{pct(time_pct)} of the time." ]
      end

    {
      status: status,
      message: message,
      time_pct: time_pct,
      spend_pct: spend_pct,
      expected_spend_cents: (budget * time_pct).round,
      daily_budget_cents: (budget.to_f / total_days).round
    }
  end

  def goal_progress(totals)
    target = campaign.kpi_target.to_i
    conv_target = Array(campaign.plan["kpis"]).find { |k| k["key"] == "conversions" }&.dig("target").to_i
    progress = {
      metric: "visitors",
      label: "Qualified visitors",
      current: totals[:visitors],
      target: target,
      pct: target.positive? ? (totals[:visitors].to_f / target).round(3) : nil
    }
    if conv_target.positive?
      progress[:secondary] = {
        metric: "conversions",
        label: (CampaignCatalog.goal(campaign.goal)&.dig(:conversion_label) || "conversions").capitalize,
        current: totals[:conversions],
        target: conv_target,
        pct: (totals[:conversions].to_f / conv_target).round(3)
      }
    end
    progress
  end

  # ── Timeline and breakdowns ────────────────────────────────────────────────

  def timeline
    first = [ start_date, campaign.created_at.to_date ].min
    last = [ @today, end_date ].min
    last = @today if last < first
    first = last - (TIMELINE_MAX_DAYS - 1) if (last - first).to_i >= TIMELINE_MAX_DAYS
    range = first.beginning_of_day..last.end_of_day

    by_day = Hash.new { |h, k| h[k] = { visitors: 0, bots: 0, conversions: 0, spend_cents: 0 } }
    if link_ids.any?
      clicks.where(created_at: range).group(Arel.sql("DATE(clicks.created_at)"), :is_bot).count.each do |(day, bot), n|
        by_day[day.to_date][bot ? :bots : :visitors] += n
      end
      goal_conversions.where(occurred_at: range).group(Arel.sql("DATE(conversions.occurred_at)")).count.each do |day, n|
        by_day[day.to_date][:conversions] += n
      end
    end
    campaign.spends.where(spent_on: first..last).group(:spent_on).sum(:amount_cents).each do |day, cents|
      by_day[day.to_date][:spend_cents] += cents
    end

    (first..last).map { |day| { date: day.iso8601 }.merge(by_day[day]) }
  end

  def breakdowns
    return { countries: [], devices: [], referrers: [] } if link_ids.empty?

    humans = clicks.where(is_bot: HUMAN)
    top = ->(scope, column) { scope.where.not(column => [ nil, "" ]).group(column).order(Arel.sql("COUNT(*) DESC")).limit(6).count }

    referrer_host = Arel.sql(
      "CASE WHEN referrer ~ '^https?://' THEN regexp_replace(referrer, '^https?://([^/?#]+).*', '\\1') ELSE referrer END"
    )
    referrers = humans.where.not(referrer: [ nil, "" ]).group(referrer_host).order(Arel.sql("COUNT(*) DESC")).limit(6).count

    {
      countries: top.call(humans, :country_name).map { |name, n| { name: name, visitors: n } },
      devices: top.call(humans, :device_type).map { |name, n| { name: name, visitors: n } },
      referrers: referrers.map { |name, n| { name: name, visitors: n } }
    }
  end

  # ── Insights ───────────────────────────────────────────────────────────────

  def insights(rows, totals, pacing)
    list = []
    real = rows.select { |r| r[:id] }
    paid = real.select { |r| r[:kind] == "paid" }
    started = real.select { |r| %w[live paused completed].include?(r[:status]) }
    planned = real.select { |r| r[:status] == "planned" }

    # First of all: a Supporters campaign is pointless while the page it sends
    # people to cannot take a payment.
    if counted_on_own_page? && SupportPayments.live_page(campaign.user.profile).nil?
      list << insight("support_off", "action", "Your page can't take support yet",
        "People from this campaign land on your thin.ly page, but there is no way for them to pay you there yet. " \
        "Switch Support on in Earnings before you spend on ads; every supporter is then counted here.",
        action: "setup_support")
    end

    if real.any? && started.empty?
      first = planned.max_by { |r| r[:budget_cents] }
      list << insight("launch_first", "action", "Launch your first channel",
        "Your plan is ready and every link is already tracking. Start with #{first[:name]}#{first[:budget_cents].positive? ? " (#{money(first[:budget_cents])})" : ''} — the launch kit walks you through it step by step.",
        channel_id: first[:id], action: "open_kit")
    elsif started.any?
      planned.select { |r| r[:budget_cents].positive? }.each do |row|
        list << insight("idle_budget_#{row[:id]}", "action", "#{row[:name]} is not live yet",
          "#{money(row[:budget_cents])} of your budget is waiting on it. Open the launch kit, or mark it skipped and move the money to a channel that is running.",
          channel_id: row[:id], action: "open_kit")
      end
    end

    paid.select { |r| r[:status] == "live" && r[:launched_at] && Time.zone.parse(r[:launched_at]) < @now - 24.hours && r[:visitors_24h].zero? }.each do |row|
      list << insight("silent_#{row[:id]}", "warn", "No visitors from #{row[:name]} in the last 24 hours",
        "Check the ad was approved and is delivering, and that its destination is the thin.ly tracked link — an ad pointing at your site directly cannot be measured.",
        channel_id: row[:id], action: "open_kit")
    end

    paid.select { |r| r[:spend_source] == "estimated" && r[:spend_cents].positive? }.first(2).each do |row|
      list << insight("confirm_spend_#{row[:id]}", "action", "Confirm what #{row[:name]} has cost so far",
        "We are estimating #{money(row[:spend_cents])} from your daily budget. Enter the real figure from the ad platform and every cost number becomes exact.",
        channel_id: row[:id], action: "log_spend")
    end

    real.select { |r| r[:clicks] >= 20 && r[:bot_share].to_f >= 0.35 }.each do |row|
      list << insight("bots_#{row[:id]}", "warn", "#{pct(row[:bot_share])} of #{row[:name]} clicks are not people",
        "#{count(row[:bots], 'click')} came from bots, crawlers or preview fetchers. They are already excluded from your numbers; if this is a paid channel, tighten the targeting or ask the platform about invalid traffic.",
        channel_id: row[:id])
    end

    list.concat(reallocation(paid, totals))

    case pacing[:status]
    when "ahead"
      list << insight("pacing_ahead", "warn", "Spending faster than planned", pacing[:message], action: "edit_budget")
    when "behind"
      list << insight("pacing_behind", "warn", "Spending slower than planned", pacing[:message])
    end

    goal = CampaignCatalog.goal(campaign.goal)
    if goal&.dig(:conversion_label) && !counted_on_own_page? && campaign.track_conversions && totals[:conversions].zero? && totals[:visitors] >= 10
      list << insight("install_tracking", "action", "See which channel produces #{goal[:conversion_label]}, not just visits",
        "#{count(totals[:visitors], 'visitor')} have arrived but no #{goal[:conversion_label]} are being reported back yet. Add one snippet to your site and cost per #{goal[:conversion_label].singularize} appears next to every channel.",
        action: "install_tracking")
    end

    if paid.any? { |r| r[:visitors].positive? } && campaign.pixel_attachments.none?
      list << insight("add_pixels", "info", "Keep the visitors you are paying for",
        "Attach a retargeting pixel and everyone who clicks a campaign link joins an audience you can advertise to again — usually the cheapest conversions you will ever buy.",
        action: "add_pixels")
    end

    target = campaign.kpi_target.to_i
    if target.positive? && totals[:visitors] >= target
      list << insight("goal_reached", "win", "Goal reached: #{count(totals[:visitors], 'qualified visitor')}",
        "You planned for #{target}.#{totals[:cost_per_visitor_cents] ? " Each one cost #{money(totals[:cost_per_visitor_cents])}." : ''}")
    end

    # One win, and it is the genuinely best channel — not merely the first that
    # is inside its own planning range.
    champion = paid.select { |r| r[:verdict][:key] == "working" && r[:visitors] >= LEARNING_VISITORS && r[:cost_per_visitor_cents] }
                   .min_by { |r| efficiency(r, paid) }
    if champion
      list << insight("win_#{champion[:id]}", "win", "#{champion[:name]} is your best buy", best_buy_reason(champion), channel_id: champion[:id])
    end

    if pacing[:status] == "finished" && totals[:visitors].positive?
      best = real.select { |r| r[:visitors].positive? }.max_by { |r| r[:visitors] }
      list << insight("wrap_up", "info", "Campaign complete",
        "#{count(totals[:visitors], 'qualified visitor')}#{totals[:cost_per_visitor_cents] ? " at #{money(totals[:cost_per_visitor_cents])} each" : ''}. #{best[:name]} brought the most. Duplicate this campaign to run the winning channels again.")
    end

    order = { "action" => 0, "warn" => 1, "win" => 2, "info" => 3 }
    list.uniq { |i| i[:key] }.sort_by.with_index { |item, index| [ order.fetch(item[:tone], 9), index ] }
  end

  # Channels are compared on cost per conversion once at least two of them have
  # produced a few conversions each — that is what the money is for. Until
  # then, cost per real visitor is the best signal there is.
  MIN_CONVERSIONS_TO_COMPARE = 3

  def compare_on_conversions?(paid)
    paid.count { |r| r[:conversions] >= MIN_CONVERSIONS_TO_COMPARE && r[:cost_per_conversion_cents] } >= 2
  end

  def efficiency(row, paid)
    if compare_on_conversions?(paid)
      row[:conversions] >= MIN_CONVERSIONS_TO_COMPARE && row[:cost_per_conversion_cents] ? row[:cost_per_conversion_cents] : Float::INFINITY
    else
      row[:cost_per_visitor_cents] || Float::INFINITY
    end
  end

  def best_buy_reason(row)
    parts = [ "#{money(row[:cost_per_visitor_cents])} per real visitor" ]
    parts << "#{money(row[:cost_per_conversion_cents])} per #{conversion_noun}" if row[:cost_per_conversion_cents]
    "#{parts.to_sentence} — the cheapest result in this campaign so far."
  end

  def conversion_noun
    (CampaignCatalog.goal(campaign.goal)&.dig(:conversion_label) || "conversions").singularize
  end

  # Compare the cheapest and the most expensive judged paid channels, and say
  # what to do with the reserve.
  def reallocation(paid, totals)
    judged = paid.select { |r| r[:cost_per_visitor_cents] && r[:visitors] >= LEARNING_VISITORS }
    out = []
    return out if judged.empty?

    on_conversions = compare_on_conversions?(paid)
    judged = judged.select { |r| efficiency(r, paid).finite? }
    best = judged.min_by { |r| efficiency(r, paid) }
    return out unless best

    unit = on_conversions ? conversion_noun : "real visitor"
    cost_key = on_conversions ? :cost_per_conversion_cents : :cost_per_visitor_cents

    if judged.size >= 2
      worst = judged.max_by { |r| efficiency(r, paid) }
      if worst[cost_key] >= best[cost_key] * 1.8 && worst[:remaining_cents].positive?
        out << insight("shift_#{worst[:id]}_#{best[:id]}", "action", "Move budget from #{worst[:name]} to #{best[:name]}",
          "#{best[:name]} brings a #{unit} for #{money(best[cost_key])}; #{worst[:name]} costs #{money(worst[cost_key])}. " \
          "Shifting the #{money(worst[:remaining_cents])} still unspent on #{worst[:name]} would buy about #{bought(worst[:remaining_cents], best[cost_key], unit)} instead of #{bought(worst[:remaining_cents], worst[cost_key], unit)}.",
          channel_id: worst[:id], action: "edit_budget")
      end
    end

    if totals[:reserve_cents].positive?
      out << insight("release_reserve", "action", "Put your #{money(totals[:reserve_cents])} reserve behind #{best[:name]}",
        "It is your cheapest channel at #{money(best[cost_key])} per #{unit} — the reserve should buy about #{bought(totals[:reserve_cents], best[cost_key], unit)} more.",
        channel_id: best[:id], action: "edit_budget")
    end
    out
  end

  def bought(cents, unit_cost, unit)
    count((cents.to_f / unit_cost).floor, unit)
  end

  def insight(key, tone, title, body, channel_id: nil, action: nil)
    { key: key, tone: tone, title: title, body: body, channel_id: channel_id, action: action }
  end

  # ── Plan, tracking, ledger ─────────────────────────────────────────────────

  def plan_block(rows)
    plan = campaign.plan || {}
    {
      generated_by: plan["generated_by"],
      summary: plan["summary"],
      kpis: plan["kpis"] || [],
      timeline: plan["timeline"] || [],
      services: service_states(plan["services"] || [], rows),
      forecast: plan["forecast"] || {},
      assumptions: plan["assumptions"] || [],
      watch_outs: plan["watch_outs"] || [],
      audience_insight: plan.dig("audience", "insight")
    }
  end

  # The fleet, with live status: a service that needs setup flips to "active"
  # once the campaign is actually using it.
  def service_states(services, rows)
    conversions = rows.sum { |r| r[:conversions].to_i }.positive?
    pixels = campaign.pixel_attachments.any?
    services.map do |service|
      state = service["state"]
      state = "active" if service["key"] == "conversions" && conversions
      state = "active" if service["key"] == "pixels" && pixels
      service.merge("state" => state)
    end
  end

  def tracking_block(totals)
    host = ENV["DEV_HOST"].to_s.chomp("/")
    {
      click_param: TrackedUrl::CLICK_ID_PARAM,
      script_url: "#{host}/t.js",
      snippet: %(<script async src="#{host}/t.js"></script>),
      event_example: %(thinly("conversion", { event: "#{supporters_goal? ? Support::CONVERSION_EVENT : 'signup'}" })),
      postback_url: "#{host}/api/v1/conversions",
      conversions_seen: totals[:conversions].positive?,
      # Supports and memberships on the customer's own page are recorded by
      # thin.ly itself, so there is no snippet to install.
      automatic: counted_on_own_page?,
      pixels: campaign.tracking_pixels.order(:id).map do |pixel|
        { id: pixel.id, provider: pixel.provider, provider_name: pixel.provider_name, pixel_id: pixel.pixel_id,
          name: pixel.name, active: pixel.active, consent_mode: pixel.consent_mode }
      end
    }
  end

  def spend_entries
    names = channels.to_h { |c| [ c.id, c.name ] }
    campaign.spends.order(spent_on: :desc, id: :desc).limit(50).map do |spend|
      { id: spend.id, channel_id: spend.campaign_channel_id, channel_name: names[spend.campaign_channel_id],
        amount_cents: spend.amount_cents, spent_on: spend.spent_on.iso8601, note: spend.note, source: spend.source }
    end
  end

  # ── Formatting ─────────────────────────────────────────────────────────────

  def money(cents)
    symbol = CampaignPlanner::CURRENCY_SYMBOLS[campaign.currency] || "#{campaign.currency} "
    precision = (cents % 100).zero? ? 0 : 2
    "#{symbol}#{ActiveSupport::NumberHelper.number_to_rounded(cents / 100.0, precision: precision, delimiter: ',')}"
  end

  def pct(fraction) = "#{(fraction.to_f * 100).round}%"

  def count(number, noun)
    "#{ActiveSupport::NumberHelper.number_to_delimited(number)} #{number == 1 ? noun : noun.pluralize}"
  end
end
