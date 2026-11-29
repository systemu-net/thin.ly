# The save list: paying customers showing the signs that come before a
# cancellation, worst first, each with the reason in plain words, what to do
# about it and a first draft of the note to send.
#
# The score is deliberately a handful of rules a rep can check by eye rather
# than a model nobody can explain: a failing card, a cancellation already
# scheduled, weeks without coming back, clicks falling away.
module AccountHealth
  WEIGHTS = {
    "cancel_scheduled" => 50,
    "payment_failing" => 45,
    "long_inactive" => 35,
    "inactive" => 25,
    "clicks_dropped" => 20,
    # A paying customer whose links got no human click in four weeks is getting
    # nothing for the money; that alone puts them on the list.
    "no_clicks" => 20
  }.freeze

  ACTIONS = {
    "cancel_scheduled" => "Offer a pause or a cheaper plan before the end date.",
    "payment_failing" => "Send the card-update link today; call if they pay $29 or more.",
    "long_inactive" => "Send their own numbers and one idea for a campaign.",
    "inactive" => "Check in with what their links did while they were away.",
    "clicks_dropped" => "Ask what changed and suggest a fresh campaign.",
    "no_clicks" => "Help them share their links where their audience is."
  }.freeze

  LISTED_FROM = 20

  module_function

  def save_list(now: Time.current, limit: 25)
    subscriptions = Subscription.paying.includes(:plans, user: :profile).to_a
    return [] if subscriptions.empty?

    users = subscriptions.map(&:user)
    ids = users.map(&:id)
    clicks = AccountSignals.click_windows(ids, now: now)
    activity = AccountSignals.last_activity(users)
    links = AccountSignals.link_counts(ids)

    rows = subscriptions.filter_map do |subscription|
      assess(subscription, clicks.fetch(subscription.user_id, [ 0, 0 ]), activity[subscription.user_id],
             links[subscription.user_id].to_i, now)
    end
    rows.sort_by { |row| [ -row[:risk_points], -row[:mrr_cents] ] }.first(limit)
  end

  def assess(subscription, click_window, active_at, link_count, now)
    recent, previous = click_window
    user = subscription.user
    reasons = []

    if subscription.cancel_at_period_end
      ends = subscription.current_period_end&.to_date
      reasons << reason("cancel_scheduled", ends ? "Cancels on #{ends.strftime("%b %-d")}" : "Cancellation scheduled")
    end
    if subscription.status == "past_due"
      failing_days = AccountSignals.days_since(subscription.past_due_since, now: now)
      reasons << reason("payment_failing", failing_days ? "Card payment failing for #{failing_days} #{"day".pluralize(failing_days)}" : "Card payment failing")
    end

    idle = AccountSignals.days_since(active_at || user.created_at, now: now).to_i
    if idle >= 30
      reasons << reason("long_inactive", "Not seen for #{idle} days")
    elsif idle >= 14
      reasons << reason("inactive", "Not seen for #{idle} days")
    end

    drop = nil
    if previous >= 20 && recent < previous * 0.5
      drop = ((1 - (recent.to_f / previous)) * 100).round
      text = recent.zero? ? "No clicks in 2 weeks, after #{previous} the 2 weeks before" : "Clicks down #{drop}% vs the two weeks before"
      reasons << reason("clicks_dropped", text)
    elsif link_count.positive? && recent.zero? && previous.zero?
      reasons << reason("no_clicks", "No clicks in 4 weeks")
    end

    points = reasons.sum { |item| item[:points] }
    return nil if points < LISTED_FROM

    top = reasons.max_by { |item| item[:points] }[:code]
    name = display_name(user)
    cancels_on = subscription.cancel_at_period_end ? subscription.current_period_end&.to_date : nil
    {
      user_id: user.id,
      email: user.email,
      name: name,
      handle: user.profile&.handle,
      plan: subscription.plan&.name.to_s.downcase.presence || "paid",
      interval: subscription.interval,
      status: subscription.status,
      mrr_cents: subscription.mrr_cents,
      cancels_on: cancels_on&.iso8601,
      risk: risk_level(points),
      risk_points: points,
      reasons: reasons.map { |item| item.slice(:code, :text) },
      action: ACTIONS.fetch(top),
      message: SalesMessages.save(top, name: name, clicks: recent, links: link_count,
                                       cancels_on: cancels_on&.strftime("%B %-d"), drop: drop),
      last_active_at: active_at&.iso8601,
      idle_days: idle,
      clicks_14d: recent,
      clicks_prior_14d: previous,
      links: link_count
    }
  end

  def reason(code, text)
    { code: code, text: text, points: WEIGHTS.fetch(code) }
  end

  def risk_level(points)
    return "high" if points >= 50
    return "medium" if points >= 30

    "low"
  end

  def display_name(user)
    user.profile&.display_name.presence || user.email.to_s.split("@").first
  end
end
