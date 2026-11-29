# Everything the sales team works from each morning, in one payload:
#
#   goal      — ARR against the target, and the monthly pace needed to reach it
#   revenue   — MRR now, paying customers, average, money at risk, plan mix
#   movements — the last 30 days of new / expansion / reactivation / contraction / churn
#   saved     — money the retention features kept (fixed cards, talked-out cancellations)
#   funnel    — last 30 days of signups: made a link, got a click, started paying
#   earning_pages — personal pages that got paid in the last 30 days (PageMetrics)
#   landing_pages — who uses landing pages now (PageMetrics)
#   save_list — paying customers at risk, worst first (AccountHealth)
#   leads     — free accounts ready to pay (LeadSignals)
#   reps      — who brought in which customers through their ?ref= link
#
# Only the link product counts; LevelCode Cloud has its own reports.
class SalesCockpit
  WINDOW = 30.days
  DEFAULT_GOAL_DOLLARS = 1_000_000
  DEFAULT_GOAL_DATE = "2027-11-30"

  def self.call(now: Time.current, limit: 25)
    new(now: now, limit: limit).as_json
  end

  def initialize(now:, limit:)
    @now = now
    @limit = limit
    @window = (now - WINDOW)..now
  end

  def as_json(*)
    reps = rep_directory
    {
      generated_at: @now.iso8601,
      goal: goal,
      revenue: revenue,
      movements: movements,
      saved: saved,
      payment_recovery: payment_recovery,
      cancel_flow: cancel_flow,
      weekly_results: WeeklyResults.experiment(now: @now),
      funnel: funnel,
      earning_pages: earning_pages,
      landing_pages: PageMetrics.landing(now: @now),
      save_list: AccountHealth.save_list(now: @now, limit: @limit),
      leads: LeadSignals.leads(now: @now, limit: @limit, reps: reps.transform_values { true }),
      reps: rep_rows(reps),
      referrals: referral_stats(reps.keys),
      notes: notes
    }
  end

  private

  def paying
    Subscription.paying
  end

  def earning_pages
    @earning_pages ||= PageMetrics.earning(now: @now)
  end

  def mrr_cents
    @mrr_cents ||= paying.sum(:mrr_cents).to_i
  end

  def paying_customers
    @paying_customers ||= paying.distinct.count(:user_id)
  end

  def arpu_cents
    paying_customers.positive? ? (mrr_cents / paying_customers.to_f).round : 0
  end

  def goal_arr_cents
    dollars = ENV["SALES_GOAL_ARR"].to_s.gsub(/[^\d]/, "").to_i
    (dollars.positive? ? dollars : DEFAULT_GOAL_DOLLARS) * 100
  end

  def goal_date
    Date.parse(ENV["SALES_GOAL_DATE"].presence || DEFAULT_GOAL_DATE)
  rescue Date::Error
    Date.parse(DEFAULT_GOAL_DATE)
  end

  def goal
    target_mrr = goal_arr_cents / 12.0
    months_left = [ (goal_date - @now.to_date).to_f / 30.44, 0.5 ].max
    gap = [ target_mrr - mrr_cents, 0 ].max
    needed = (gap / months_left).round
    net = movement_totals.values.sum
    {
      target_arr_cents: goal_arr_cents,
      target_date: goal_date.iso8601,
      arr_cents: mrr_cents * 12,
      progress: goal_arr_cents.positive? ? ((mrr_cents * 12) / goal_arr_cents.to_f).round(4) : 0,
      months_left: months_left.round(1),
      needed_net_new_mrr_cents_per_month: needed,
      net_new_mrr_cents_last_30_days: net,
      on_pace: net >= needed,
      customers_to_go: arpu_cents.positive? ? (gap / arpu_cents).ceil : nil
    }
  end

  def revenue
    by_plan = paying.joins(:plans).group("LOWER(plans.name)").sum(:mrr_cents)
    annual = paying.where(interval: "year").sum(:mrr_cents).to_i
    at_risk = paying.where(status: "past_due").or(paying.where(cancel_at_period_end: true)).sum(:mrr_cents).to_i
    {
      mrr_cents: mrr_cents,
      arr_cents: mrr_cents * 12,
      paying_customers: paying_customers,
      arpu_cents: arpu_cents,
      at_risk_mrr_cents: at_risk,
      annual_share: mrr_cents.positive? ? (annual / mrr_cents.to_f).round(3) : 0,
      by_plan: by_plan.map { |plan, cents| { plan: plan, mrr_cents: cents.to_i } }.sort_by { |row| -row[:mrr_cents] },
      # thin.ly's cut of supports and memberships. The app now reads
      # earning_pages.fee_cents; this stays for builds that still read it here.
      support_fees_last_30_days_cents: earning_pages[:fee_cents]
    }
  end

  # Lines written on the first deploy only to record what customers already paid
  # are not new revenue, so they stay out of every "last 30 days" number.
  def window_events
    AccountEvent.mrr.during(@window).where.not("account_events.properties @> ?", { backfilled: true }.to_json)
  end

  def movement_totals
    @movement_totals ||= window_events.group(:name).sum(:mrr_delta_cents).transform_values(&:to_i)
  end

  def movements
    counts = window_events.group(:name).count
    churn = window_events.named(AccountEvent::MRR_CHURN)
    churn_cents = churn.group(Arel.sql("account_events.properties ->> 'cause'")).sum(:mrr_delta_cents)
    churn_counts = churn.group(Arel.sql("account_events.properties ->> 'cause'")).count
    failed_cents = churn_cents["failed_payment"].to_i
    chose_cents = churn_cents.values.sum.to_i - failed_cents
    failed_count = churn_counts["failed_payment"].to_i
    chose_count = churn_counts.values.sum.to_i - failed_count

    churned_customers = churn_counts.values.sum.to_i
    gained = counts[AccountEvent::MRR_NEW].to_i + counts[AccountEvent::MRR_REACTIVATION].to_i +
             counts[AccountEvent::MRR_RESUMED].to_i
    customers_at_start = [ paying_customers - gained + churned_customers + counts[AccountEvent::MRR_PAUSED].to_i, 0 ].max
    mrr_at_start = mrr_cents - movement_totals.values.sum
    lost = -(movement_totals[AccountEvent::MRR_CHURN].to_i + movement_totals[AccountEvent::MRR_CONTRACTION].to_i)

    {
      days: WINDOW.in_days.to_i,
      new: line(AccountEvent::MRR_NEW, counts),
      expansion: line(AccountEvent::MRR_EXPANSION, counts),
      reactivation: line(AccountEvent::MRR_REACTIVATION, counts),
      resumed: line(AccountEvent::MRR_RESUMED, counts),
      paused: line(AccountEvent::MRR_PAUSED, counts),
      contraction: line(AccountEvent::MRR_CONTRACTION, counts),
      churn_chose_to_leave: { mrr_cents: chose_cents, customers: chose_count },
      churn_failed_payment: { mrr_cents: failed_cents, customers: failed_count },
      net_mrr_cents: movement_totals.values.sum,
      customer_churn_rate: customers_at_start.positive? ? (churned_customers / customers_at_start.to_f).round(4) : nil,
      revenue_churn_rate: mrr_at_start.positive? ? (lost / mrr_at_start.to_f).round(4) : nil
    }
  end

  def line(name, counts)
    { mrr_cents: movement_totals[name].to_i, customers: counts[name].to_i }
  end

  # What the retention features kept, by name ("retention.payment_recovered",
  # "retention.cancel_saved", ...). mrr_after_cents is the monthly revenue kept.
  # Only "retention.*" lines are saves; failures are written as "billing.*".
  def saved
    scope = AccountEvent.where("account_events.name LIKE 'retention.%'").during(@window)
    counts = scope.group(:name).count
    cents = scope.group(:name).sum(:mrr_after_cents)
    counts.keys.sort.map do |name|
      { name: name.delete_prefix("retention."), customers: counts[name].to_i, mrr_cents: cents[name].to_i }
    end
  end

  # Of the cards that started failing in the window, how many were fixed — the
  # number to hold against the industry's ~13% median recovery.
  def payment_recovery
    failed_ids = AccountEvent.named(PaymentRecovery::FAILED_EVENT).during(@window).distinct.pluck(:user_id)
    recovered = AccountEvent.named(PaymentRecovery::SAVED_EVENT).during(@window).where(user_id: failed_ids).distinct.count(:user_id)
    still_failing = Subscription.where(product: RevenueLedger::PRODUCT, user_id: failed_ids).where.not(past_due_since: nil).count
    {
      days: WINDOW.in_days.to_i,
      failed: failed_ids.size,
      recovered: recovered,
      still_trying: still_failing,
      rate: failed_ids.any? ? (recovered / failed_ids.size.to_f).round(3) : nil
    }
  end

  # Customers who reached the end of the in-app cancel flow: how many stayed
  # (an offer, or "keep my plan" after scheduling), which offers worked, and
  # why people want to leave — the save rate to hold against 15–30%.
  def cancel_flow
    scope = AccountEvent.during(@window)
    saved = scope.named(SaveOffers::SAVED)
    undone = scope.named(SaveOffers::UNDONE).count
    scheduled = scope.named(SaveOffers::SCHEDULED)
    decided = saved.count + scheduled.count
    reasons = AccountEvent.during(@window).named([ SaveOffers::SAVED, SaveOffers::SCHEDULED ])
                          .group(Arel.sql("account_events.properties ->> 'reason'")).count
    {
      days: WINDOW.in_days.to_i,
      decided: decided,
      stayed: saved.count + undone,
      canceled: scheduled.count,
      undone: undone,
      rate: decided.positive? ? ((saved.count + undone) / decided.to_f).clamp(0, 1).round(3) : nil,
      kept_mrr_cents: saved.sum(:mrr_after_cents).to_i + scope.named(SaveOffers::UNDONE).sum(:mrr_after_cents).to_i,
      offers: saved.group(Arel.sql("account_events.properties ->> 'offer'")).count,
      reasons: reasons.filter_map { |key, n| key && { reason: key, label: SaveOffers::REASONS[key] || key, count: n } }
                      .sort_by { |row| -row[:count] }
    }
  end

  def funnel
    # Fan accounts (people who signed up on a creator's page) aren't customers.
    signups = User.creators.where(created_at: @window)
    ids = signups.select(:id)
    {
      days: WINDOW.in_days.to_i,
      signups: signups.count,
      made_a_link: Link.where(user_id: ids).distinct.count(:user_id),
      got_a_click: Click.joins(:link).where(links: { user_id: ids }, is_bot: [ false, nil ]).distinct.count("links.user_id"),
      started_paying: Subscription.paying.where(user_id: ids).distinct.count(:user_id)
    }
  end

  # Staff with a profile handle; their handle is their referral code.
  def rep_directory
    User.where(role: %w[sales admin]).includes(:profile).each_with_object({}) do |user, map|
      handle = user.profile&.handle.to_s.downcase
      map[handle] = user if handle.present?
    end
  end

  def rep_rows(reps)
    return [] if reps.empty?

    handles = reps.keys
    ref = Arel.sql("users.signup_attribution -> 'params' ->> 'ref'")
    attributed = User.creators.where("users.signup_attribution -> 'params' ->> 'ref' IN (?)", handles)
    all_time = attributed.group(ref).count
    recent = attributed.where(created_at: @window).group(ref).count
    paying_rows = Subscription.paying.joins(:user).merge(attributed)
    paying_mrr = paying_rows.group(ref).sum(:mrr_cents)
    paying_count = paying_rows.group(ref).distinct.count(:user_id)

    reps.map do |handle, user|
      {
        handle: handle,
        name: user.profile&.display_name.presence || handle,
        role: user.role,
        referral_link: "#{SalesMessages.app_origin}/register?ref=#{handle}",
        signups: all_time[handle].to_i,
        signups_last_30_days: recent[handle].to_i,
        paying_customers: paying_count[handle].to_i,
        mrr_cents: paying_mrr[handle].to_i
      }
    end.sort_by { |row| [ -row[:mrr_cents], -row[:signups] ] }
  end

  # Customers bringing customers ("Give $10, get $10"), apart from the reps.
  def referral_stats(staff_handles)
    ref = "users.signup_attribution -> 'params' ->> 'ref'"
    referred = User.creators.where("#{ref} IS NOT NULL")
    referred = referred.where("#{ref} NOT IN (?)", staff_handles) if staff_handles.any?
    credits = AccountEvent.named([ Referrals::REWARDED, Referrals::WELCOMED ]).during(@window).count
    {
      days: WINDOW.in_days.to_i,
      signups: referred.where(created_at: @window).count,
      paying_now: Subscription.paying.where(user_id: referred.select(:id)).distinct.count(:user_id),
      mrr_cents: Subscription.paying.where(user_id: referred.select(:id)).sum(:mrr_cents).to_i,
      credits_given_cents: credits * Referrals::CREDIT_CENTS
    }
  end

  def notes
    list = []
    unpriced = Subscription.where(product: RevenueLedger::PRODUCT, status: RevenueLedger::PAYING_STATUSES, mrr_cents: 0).count
    if unpriced.positive?
      list << "#{unpriced} paying #{"subscription".pluralize(unpriced)} #{unpriced == 1 ? "has" : "have"} no amount recorded yet, " \
              "so MRR is understated. Run bin/rails revenue:backfill (add FROM_STRIPE=1 for exact amounts)."
    end
    if AccountEvent.where("account_events.properties @> ?", { backfilled: true }.to_json).exists?
      list << "Revenue that existed before the ledger was recorded once and is left out of \"last 30 days\"."
    end
    list << "Sign-ins are recorded from this release on; until a customer signs in again, their newest link stands in for \"last seen\"."
    other = earning_pages[:currencies] - [ "USD" ]
    if other.any?
      list << "Some money paid to pages was in #{other.to_sentence}; the page totals add it as if it were dollars."
    end
    list
  end
end
