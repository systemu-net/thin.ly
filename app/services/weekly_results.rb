# "Your week on thin.ly" — every Monday, each customer's own results: human
# clicks against the week before, the links that did best, QR scans, new
# supporters, how a running campaign is doing, and one concrete next step.
#
# Whether it actually keeps customers is not assumed: a fixed 10% of accounts
# (picked by a hash of their id, so it never changes) never get it, and the
# sales cockpit compares how often each group cancels.
#
# An account with nothing to report hears from us at most every four weeks.
module WeeklyResults
  PREFERENCE = "weekly_results".freeze
  HOLDOUT_PERCENT = 10
  QUIET_EVERY = 28.days
  MIN_GAP = 6.days
  # Below this many clicks the week before, "+481%" says more about the small
  # base than the week, so the email says "up from 83" instead.
  PERCENT_FROM = 50

  module_function

  def holdout?(user_or_id)
    id = user_or_id.respond_to?(:id) ? user_or_id.id : user_or_id
    Digest::SHA256.hexdigest("weekly-results-holdout:#{id}").to_i(16) % 100 < HOLDOUT_PERCENT
  end

  def subscribed?(user)
    user.email_preferences.to_h[PREFERENCE] != false
  end

  # Accounts with something of theirs to report on: a link, or a Support page.
  def audience
    with_links = User.where(id: Link.select(:user_id))
    with_support = User.where(id: Profile.joins(:support_page).select(:user_id))
    with_links.or(with_support).where.not("users.email_preferences @> ?", { PREFERENCE => false }.to_json)
  end

  def send_all!(now: Time.current)
    sent = []
    audience.where("users.last_weekly_results_at IS NULL OR users.last_weekly_results_at < ?", now - MIN_GAP)
            .includes(:profile, :plans).find_each do |user|
      next if holdout?(user)

      report = report_for(user, now: now)
      next if report[:quiet] && user.last_weekly_results_at && user.last_weekly_results_at > now - QUIET_EVERY

      WeeklyResultsMailer.with(user: user, report: report).weekly.deliver_later
      user.update_columns(last_weekly_results_at: now)
      sent << user.id
    end
    sent
  end

  def report_for(user, now: Time.current)
    week = (now - 7.days)..now
    prior = (now - 14.days)...(now - 7.days)
    human = Click.where(link_id: user.links.select(:id), is_bot: [ false, nil ])
    clicks = human.where(created_at: week).count
    before = human.where(created_at: prior).count
    support = Support.paid.where(user_id: user.id, paid_at: week)
    supporters = support.count

    report = {
      week_ending: now.to_date.iso8601,
      clicks: clicks,
      clicks_before: before,
      change_percent: before >= PERCENT_FROM ? (((clicks - before) * 100.0) / before).round : nil,
      qr_scans: human.where(created_at: week, source: "qr").count,
      top_links: top_links(human.where(created_at: week)),
      supporters: supporters,
      earned_cents: support.sum(:amount_cents).to_i,
      campaign: running_campaign(user, week),
      links: user.links.count
    }
    report[:quiet] = clicks.zero? && before.zero? && supporters.zero? && report[:campaign].nil?
    report[:next_step] = next_step(user, report, now: now)
    report
  end

  def top_links(scope)
    counts = scope.group(:link_id).order(Arel.sql("COUNT(*) DESC")).limit(3).count
    links = Link.where(id: counts.keys).index_by(&:id)
    counts.filter_map do |link_id, n|
      link = links[link_id]
      next unless link

      { title: link.title.presence || link.original_url.to_s.sub(%r{\Ahttps?://}, "").first(60), url: link.shortened_url, clicks: n }
    end
  end

  def running_campaign(user, week)
    campaign = user.link_campaigns.where(default: false, state: "active").where.not(launched_at: nil).order(launched_at: :desc).first
    return nil unless campaign

    visitors = Click.joins(:link).where(links: { link_campaign_id: campaign.id }, is_bot: [ false, nil ], created_at: week).count
    { name: campaign.name, visitors: visitors, budget_cents: campaign.budget_cents.to_i, id: campaign.id }
  end

  # One thing to do next, picked from what the account actually did.
  def next_step(user, report, now:)
    origin = SalesMessages.app_origin
    return step("Make your first short link: paste any address on your Home page and it's ready to share.", "Make a link", "#{origin}/") if report[:links].zero?

    if report[:clicks].zero? && report[:clicks_before].zero?
      return step("Your links haven't had clicks yet. Put one in your bio or your next post — that's where most first clicks come from.",
                  "Open your links", "#{origin}/links")
    end

    plan = user.plan
    if PlanEntitlements.tier(user) == "free" && plan
      used = plan.links_created_within_last_30_days
      if plan.links.to_i.positive? && used >= plan.links * 0.8
        return step("You've made #{used} of your #{plan.links} links this month. Creator gives you 300 a month for $9.",
                    "See plans", "#{origin}/plans")
      end
    end

    if user.profile&.support_page.nil? && report[:clicks] >= 50
      return step("People click your links — let them support you too. Turning on Support takes about two minutes.",
                  "Set up Support", "#{origin}/earnings")
    end

    if report[:campaign].nil?
      return step("Have something to promote this week? Tell thin.ly the goal and the budget, and it drafts the whole campaign.",
                  "Plan a campaign", "#{origin}/campaigns/new")
    end

    best = report[:top_links].first
    text = best ? "Your best link this week was “#{best[:title]}”. Share it again where it worked." : "Check how your links did, and share the best one again."
    step(text, "Open your links", "#{origin}/links")
  end

  def step(text, label, url)
    { text: text, label: label, url: url }
  end

  # ── unsubscribe links ───────────────────────────────────────────────────────

  # URL-safe, so the token can sit in a path; signed, so nobody can turn off
  # someone else's emails. It does not expire: an unsubscribe link must keep
  # working for as long as the email sits in an inbox.
  def verifier
    @verifier ||= ActiveSupport::MessageVerifier.new(
      Rails.application.key_generator.generate_key("email-preferences-unsubscribe"),
      digest: "SHA256", serializer: JSON, url_safe: true
    )
  end

  def unsubscribe_token(user)
    verifier.generate({ "user_id" => user.id, "email" => PREFERENCE }, purpose: :unsubscribe)
  end

  def user_for_token(token)
    data = verifier.verified(token.to_s, purpose: :unsubscribe)
    data.is_a?(Hash) && data["email"] == PREFERENCE ? User.find_by(id: data["user_id"]) : nil
  end

  def set_subscribed!(user, on)
    user.update_columns(email_preferences: user.email_preferences.to_h.merge(PREFERENCE => on ? true : false))
  end

  # ── does it work? ───────────────────────────────────────────────────────────

  # Among customers who were paying in the last 60 days, how often each group
  # cancelled — with a plain verdict on whether the gap is more than chance.
  def experiment(now: Time.current, window: 60.days)
    churned_ids = AccountEvent.named(AccountEvent::MRR_CHURN).during((now - window)..now)
                              .where("account_events.properties ->> 'cause' = 'canceled'").distinct.pluck(:user_id).compact
    paying_ids = Subscription.paying.distinct.pluck(:user_id)
    groups = { treated: { customers: 0, churned: 0 }, holdout: { customers: 0, churned: 0 } }
    (paying_ids | churned_ids).each do |id|
      group = holdout?(id) ? :holdout : :treated
      groups[group][:customers] += 1
      groups[group][:churned] += 1 if churned_ids.include?(id)
    end
    groups.each_value { |g| g[:rate] = g[:customers].positive? ? (g[:churned] / g[:customers].to_f).round(4) : nil }

    p_value = two_proportion_p(groups[:treated], groups[:holdout])
    {
      window_days: window.in_days.to_i,
      sent_last_7_days: User.where(last_weekly_results_at: (now - 7.days)..now).count,
      treated: groups[:treated],
      holdout: groups[:holdout],
      p_value: p_value&.round(3),
      verdict: verdict(groups, p_value)
    }
  end

  def two_proportion_p(a, b)
    return nil if a[:customers].zero? || b[:customers].zero?

    pooled = (a[:churned] + b[:churned]) / (a[:customers] + b[:customers]).to_f
    return nil if pooled.zero? || pooled == 1

    se = Math.sqrt(pooled * (1 - pooled) * ((1.0 / a[:customers]) + (1.0 / b[:customers])))
    z = ((a[:churned] / a[:customers].to_f) - (b[:churned] / b[:customers].to_f)).abs / se
    Math.erfc(z / Math.sqrt(2)) # two-sided
  end

  def verdict(groups, p_value)
    small = groups.values.any? { |g| g[:customers] < 30 } || groups.values.sum { |g| g[:churned] } < 10
    return "Too early to tell — the groups are still small." if small || p_value.nil?

    treated, holdout = groups[:treated][:rate], groups[:holdout][:rate]
    if p_value < 0.05
      treated < holdout ? "Customers who get it cancel less — the difference is unlikely to be chance." : "Customers who get it cancel more — worth a look."
    else
      "No clear difference yet."
    end
  end
end
