# What Home shows at the start of the day, in one request: what happened since
# yesterday in a sentence, the steps from an empty page to the first supporter
# (PageSetup), four numbers that matter (each against the period before), a
# plan of at most seven things to do today — most urgent first, each with why
# and one button — the links that are working, and where the account stands on
# its plan.
#
# Built after Shopify's "things to do next", HubSpot's daily task queue and
# Stripe's headline numbers: read it once in the morning and the day is planned.
class TodayBrief
  MAX_TASKS = 7
  PERCENT_FROM = HonestChange::PERCENT_FROM
  # First-week steps the plan leaves out: the setup steps above it show the
  # page and Support, and Support isn't offered at all while payments are off.
  SETUP_STEPS = %w[page support].freeze

  def self.for(user, now: Time.current) = new(user, now: now).as_json

  def initialize(user, now:)
    @user = user
    @now = now
    @today = now.to_date
  end

  def as_json(*)
    {
      generated_at: @now.iso8601,
      summary: summary,
      setup: setup,
      numbers: numbers,
      daily_clicks: daily_clicks,
      plan: plan,
      best_links: best_links,
      usage: usage
    }
  end

  private

  attr_reader :user, :now

  # ── raw figures ────────────────────────────────────────────────────────────

  def human_clicks
    @human_clicks ||= Click.where(link_id: user.links.select(:id), is_bot: [ false, nil ])
  end

  def yesterday = (@today - 1).beginning_of_day..(@today - 1).end_of_day
  def day_before = (@today - 2).beginning_of_day..(@today - 2).end_of_day
  def last_7 = (now - 7.days)..now
  def prior_7 = (now - 14.days)...(now - 7.days)

  def clicks_yesterday = @clicks_yesterday ||= human_clicks.where(created_at: yesterday).count
  def clicks_day_before = @clicks_day_before ||= human_clicks.where(created_at: day_before).count
  def clicks_7 = @clicks_7 ||= human_clicks.where(created_at: last_7).count
  def clicks_prior_7 = @clicks_prior_7 ||= human_clicks.where(created_at: prior_7).count

  def support_page
    @support_page ||= user.profile&.support_page
  end

  def setup
    @setup ||= PageSetup.for(user)
  end

  def supports_7
    @supports_7 ||= Support.paid.where(user_id: user.id, paid_at: last_7)
  end

  def running_campaigns
    @running_campaigns ||= user.link_campaigns.where(default: false, state: "active").where.not(launched_at: nil)
                               .select { |campaign| campaign.ends_on.nil? || campaign.ends_on >= @today }
  end

  def campaign_cards
    @campaign_cards ||= CampaignReport.cards(running_campaigns, now: now)
  end

  # ── the sentence ───────────────────────────────────────────────────────────

  def summary
    parts = []
    if clicks_yesterday.positive?
      parts << "#{count(clicks_yesterday)} #{clicks_yesterday == 1 ? "person" : "people"} clicked your links yesterday#{change_words(clicks_yesterday, clicks_day_before)}"
    elsif clicks_7.positive?
      parts << "no clicks yesterday, #{count(clicks_7)} in the last 7 days"
    end
    if supports_7.any?
      parts << "#{supports_7.count} #{"supporter".pluralize(supports_7.count)} gave #{money(supports_7.sum(:amount_cents))} this week"
    end
    running_campaigns.first(1).each do |campaign|
      card = campaign_cards[campaign.id] || {}
      parts << "#{campaign.name} has spent #{money(card[:spend_cents].to_i)} of #{money(campaign.budget_cents)}" if campaign.budget_cents.to_i.positive?
    end
    return quiet_start if parts.empty?

    sentence = parts.join(", ")
    "#{sentence[0].upcase}#{sentence[1..]}."
  end

  # Nothing happened this week. Until the page is set up, the steps under this
  # sentence are what to do.
  def quiet_start
    return "A quiet start: nothing has been clicked yet. The plan below gets your first clicks." if setup[:done] == setup[:total]
    return "A quiet start. The steps below take your page to its first supporter." if setup[:payments]

    "A quiet start. The steps below get your page ready to share."
  end

  def change_words(current, before)
    return "" if before.zero?
    return " (the same as the day before)" if current == before
    return " (#{current > before ? "up" : "down"} from #{count(before)} the day before)" if before < PERCENT_FROM

    pct = (((current - before) * 100.0) / before).round
    " (#{pct.positive? ? "up" : "down"} #{pct.abs}% on the day before)"
  end

  # ── four numbers ───────────────────────────────────────────────────────────

  def numbers
    list = [
      number("clicks_yesterday", "Clicks yesterday", count(clicks_yesterday), compare(clicks_yesterday, clicks_day_before, "the day before"),
             "People only — bots left out", "/links"),
      number("clicks_7", "Clicks, last 7 days", count(clicks_7), compare(clicks_7, clicks_prior_7, "the 7 days before"),
             "#{count(human_clicks.where(created_at: last_7, source: "qr").count)} from QR codes", "/links")
    ]
    list << if support_page
      number("supporters_7", "Supporters, last 7 days", count(supports_7.count), nil,
             "#{money(supports_7.sum(:amount_cents))} received", "/earnings")
    else
      number("links_made", "Links made, last 30 days", count(links_used), nil, "of #{count(links_limit)} on your plan", "/links")
    end
    campaign = running_campaigns.first
    list << if campaign
      card = campaign_cards[campaign.id] || {}
      number("campaign_visitors", "Campaign visitors", count(card[:visitors].to_i), nil,
             "#{campaign.name} · #{money(card[:spend_cents].to_i)} spent", "/campaigns/#{campaign.id}")
    else
      number("pages", "Your page", user.profile&.handle ? "@#{user.profile.handle}" : "—", nil,
             "#{count(user.profile&.profile_links&.count.to_i)} links on it", user.profile&.handle ? "/@#{user.profile.handle}" : "/settings/profile")
    end
    list
  end

  def number(key, label, value, change, hint, path)
    { key: key, label: label, value: value, change: change, hint: hint, path: path }
  end

  # { direction: "up" | "down" | "flat", text: "+18% vs the day before" }
  def compare(current, before, period) = HonestChange.compare(current, before, period)

  def daily_clicks
    counts = human_clicks.where(created_at: (@today - 6).beginning_of_day..now)
                         .group(Arel.sql("DATE(clicks.created_at)")).count
                         .transform_keys { |day| day.to_date }
    (0..6).map do |offset|
      day = @today - (6 - offset)
      { date: day.iso8601, clicks: counts[day].to_i }
    end
  end

  # ── the plan for today ─────────────────────────────────────────────────────

  def plan
    tasks = []
    tasks.concat(staff_tasks) if user.staff?
    tasks.concat(billing_tasks)
    tasks.concat(campaign_tasks)
    tasks.concat(supporter_tasks)
    tasks.concat(link_tasks)
    tasks.concat(limit_tasks)
    tasks.concat(first_week_tasks)
    tasks.concat(filler_tasks(tasks))
    tasks.uniq { |task| task[:key] }.first(MAX_TASKS)
  end

  def task(key, title, why, cta, url, kind:, copy: nil)
    { key: key, title: title, why: why, cta: cta, url: url, kind: kind, copy: copy }.compact
  end

  def staff_tasks
    contacted = AccountEvent.named("sales.contacted").where(occurred_at: (now - 7.days)..now).distinct.pluck(:user_id)
    save = AccountHealth.save_list(now: now, limit: 50).reject { |row| contacted.include?(row[:user_id]) }
    leads = LeadSignals.leads(now: now, limit: 50).reject { |row| contacted.include?(row[:user_id]) }
    list = []
    if save.any?
      at_risk = save.sum { |row| row[:mrr_cents] }
      list << task("sales_save", "Reach #{save.size} paying #{"customer".pluralize(save.size)} at risk",
                   "#{money(at_risk)} a month between them; the worst first, with a draft note for each.",
                   "Open the save list", "/sales", kind: "money")
    end
    if leads.any?
      list << task("sales_leads", "Follow up #{leads.size} free #{"account".pluralize(leads.size)} ready to buy",
                   "Each shows a buying signal and the plan that fits.", "Open the leads", "/sales", kind: "money")
    end
    list
  end

  def billing_tasks
    subscription = user.thinly_subscription
    return [] unless subscription

    list = []
    if subscription.past_due_since || subscription.status == "past_due"
      amount = subscription.dunning.to_h["amount_cents"]
      list << task("billing_card", "Update your card",
                   "Your #{amount ? "#{money(amount)} " : ""}payment didn't go through. Nothing has stopped yet.",
                   "Update card", "/settings/billing?fix=card", kind: "money")
    end
    if subscription.cancel_at_period_end && subscription.current_period_end
      list << task("billing_ending", "Your plan ends on #{subscription.current_period_end.strftime("%B %-d")}",
                   "Keep it with one click, or let it go — your links keep working either way.",
                   "Review", "/settings/billing?keep=1", kind: "money")
    end
    list
  end

  def campaign_tasks
    running_campaigns.first(2).flat_map do |campaign|
      report = CampaignReport.call(campaign, now: now)
      pacing = report[:pacing] || {}
      list = []
      if %w[ahead behind].include?(pacing[:status].to_s)
        list << task("campaign_pacing_#{campaign.id}", "#{campaign.name}: #{pacing[:status] == "ahead" ? "spending faster than planned" : "spending slower than planned"}",
                     pacing[:message].to_s, "Open campaign", "/campaigns/#{campaign.id}", kind: "campaign")
      end
      insight = Array(report[:insights]).find { |item| %w[action warn].include?(item[:tone].to_s) }
      if insight
        list << task("campaign_#{campaign.id}_#{insight[:key]}", "#{campaign.name}: #{insight[:title]}",
                     insight[:body].to_s.truncate(160), "Open campaign", "/campaigns/#{campaign.id}", kind: "campaign")
      end
      list
    end
  rescue StandardError => e
    Rails.logger.warn("[TodayBrief] campaign tasks skipped for user #{user.id}: #{e.class}: #{e.message}")
    []
  end

  def supporter_tasks
    waiting = Support.paid.where(user_id: user.id, reply: nil, hidden: false, paid_at: (now - 30.days)..now).count
    return [] if waiting.zero?

    [ task("supporters_reply", "Thank #{waiting} #{"supporter".pluralize(waiting)} who #{waiting == 1 ? "hasn't" : "haven't"} heard back",
           "A reply shows under their message on your page — it takes a minute.", "Reply", "/earnings", kind: "people") ]
  end

  def link_tasks
    list = []
    expiring = user.links.where(state: "active", expires_at: now..(now + 3.days)).count
    if expiring.positive?
      list << task("links_expiring", "#{expiring} #{"link".pluralize(expiring)} #{expiring == 1 ? "stops" : "stop"} working within 3 days",
                   "Extend #{expiring == 1 ? "it" : "them"} if #{expiring == 1 ? "it's" : "they're"} still being shared.", "Review links", "/links?state=active", kind: "links")
    end

    best = best_links.first
    if best && best[:clicks_yesterday].to_i >= 5
      list << task("best_link", "Share “#{best[:title]}” again",
                   "#{count(best[:clicks_yesterday])} clicks yesterday — your best link. The place it worked usually works twice.",
                   "Copy link", nil, kind: "links", copy: best[:short_url])
    elsif user.links.exists? && clicks_7.zero? && clicks_prior_7.zero? && user.links.minimum(:created_at) < now - 14.days
      list << task("links_quiet", "Share one link where your audience is",
                   "No clicks in two weeks. A link in your bio or your next post is the quickest way to change that.",
                   "Open links", "/links", kind: "links")
    end
    list
  end

  def limit_tasks
    return [] unless PlanEntitlements.tier(user) == "free" && links_limit.positive?
    return [] unless links_used >= links_limit * 0.8

    suggestion = PlanFit.suggestion_for("free", "links")
    [ task("limit_links", "You've made #{links_used} of #{links_limit} links this month",
           suggestion ? "#{suggestion[:label]} gives you #{suggestion[:allowance]} for #{money(suggestion[:month_cents])}." : "A bigger plan raises the limit.",
           "See plans", "/plans", kind: "plan") ]
  end

  # A new account's first steps, until they're done (or the guide is closed).
  def first_week_tasks
    guide = FirstWeek.guide(user)
    return [] if guide[:hidden]

    guide[:steps].reject { |step| step[:done] || SETUP_STEPS.include?(step[:key]) }.map do |step|
      task("first_#{step[:key]}", step[:title], step[:text], step[:cta], step[:path], kind: "setup")
    end
  end

  # A short day still gets one useful idea.
  def filler_tasks(tasks)
    return [] if tasks.size >= 3

    list = []
    unless running_campaigns.any?
      list << task("plan_campaign", "Plan a campaign for the week ahead",
                   "Tell thin.ly what you promote and the budget; it drafts the channels, the links and the copy.",
                   "Plan a campaign", "/campaigns/new", kind: "campaign")
    end
    if (link = Referrals.link_for(user)) && !user.staff?
      list << task("invite", "Invite a friend: you both get $10",
                   "When someone who signs up through your link starts paying, $10 comes off both your bills.",
                   "Copy invite link", nil, kind: "people", copy: link)
    end
    list
  end

  # ── what's working ─────────────────────────────────────────────────────────

  def best_links
    @best_links ||= begin
      week = human_clicks.where(created_at: last_7).group(:link_id).order(Arel.sql("COUNT(*) DESC")).limit(5).count
      ids = week.keys
      prior = human_clicks.where(link_id: ids, created_at: prior_7).group(:link_id).count
      yday = human_clicks.where(link_id: ids, created_at: yesterday).group(:link_id).count
      links = Link.where(id: ids).index_by(&:id)
      week.filter_map do |link_id, clicks|
        link = links[link_id]
        next unless link

        {
          lookup_code: link.lookup_code,
          title: link.title.presence || link.original_url.to_s.sub(%r{\Ahttps?://}, "").first(60),
          short_url: link.shortened_url,
          destination: link.original_url,
          clicks_7d: clicks,
          clicks_prior_7d: prior[link_id].to_i,
          clicks_yesterday: yday[link_id].to_i
        }
      end
    end
  end

  # ── plan usage ─────────────────────────────────────────────────────────────

  def links_used = @links_used ||= user.plan&.links_created_within_last_30_days.to_i
  def links_limit = @links_limit ||= user.plan&.links.to_i

  def usage
    tier = PlanEntitlements.tier(user)
    {
      plan: tier,
      plan_label: tier.capitalize,
      links_used: links_used,
      links_limit: links_limit,
      near_limit: links_limit.positive? && links_used >= links_limit * 0.8
    }
  end

  def money(cents)
    dollars = cents.to_i / 100.0
    dollars == dollars.round ? "$#{count(dollars.round)}" : format("$%.2f", dollars)
  end

  def count(number)
    ActiveSupport::NumberHelper.number_to_delimited(number)
  end
end
