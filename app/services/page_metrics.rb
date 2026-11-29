# What the personal-page focus is measured by (owner, 2026-11-28), for the
# sales cockpit:
#
#   earning — personal pages that got paid in the last 30 days, the number to
#             grow; the money those pages took and thin.ly's cut; how far
#             creators get from making a page to being paid; and the actual
#             figures next to the assumptions behind the "1% of the category"
#             math
#   landing — who uses landing pages now, so a change to how they are sold
#             rests on who would notice
#
# A page earns when it took a support or a membership payment in the window.
# Fully refunded supports and payments don't count; a partly refunded one
# counts at what the creator kept. Money in other currencies is added as if it
# were dollars, as elsewhere in the cockpit; `currencies` says when that
# happened.
class PageMetrics
  WINDOW = 30.days
  CUSTOMER_ROWS = 10
  # About 1% of the 2M+ creators Buy Me a Coffee says it has.
  # EARNING_PAGES_GOAL overrides it.
  DEFAULT_GOAL = 20_000
  # The planning assumptions behind the 1% math (2026-11-28), shown next to
  # what the pages actually do.
  ASSUMED = { average_paid_cents: 15_000, fee_share: 0.04, paid_plan_share: 0.15 }.freeze
  KEPT = Arel.sql("membership_payments.amount_cents - membership_payments.refunded_cents")

  def self.earning(now: Time.current) = new(now: now).earning
  def self.landing(now: Time.current, limit: CUSTOMER_ROWS) = new(now: now).landing(limit: limit)

  def initialize(now:)
    @now = now
    @window = (now - WINDOW)..now
    @prior = (now - (2 * WINDOW))...(now - WINDOW)
  end

  def earning
    supports = Support.paid.where(paid_at: @window)
    payments = member_payments(@window)
    pages = earning_profile_ids.size
    {
      days: WINDOW.in_days.to_i,
      switched_on: SupportPayments.enabled?,
      goal: goal,
      goal_basis: custom_goal ? nil : "about 1% of the 2M+ creators Buy Me a Coffee says it has",
      pages: pages,
      pages_prior: profile_ids_paid_in(@prior).size,
      progress: (pages / goal.to_f).round(6),
      paid_cents: supports.sum(:amount_cents).to_i + payments.sum(KEPT).to_i,
      fee_cents: supports.sum(:platform_fee_cents).to_i + payments.sum("membership_payments.fee_cents").to_i,
      supports: supports.count,
      member_payments: payments.count,
      members_now: Membership.where(status: "active").count,
      on_paid_plan: Subscription.paying.where(user_id: earning_user_ids).distinct.count(:user_id),
      assumed: ASSUMED,
      currencies: (supports.distinct.pluck(:currency) + payments.distinct.pluck("membership_payments.currency")).compact.uniq.sort,
      funnel: funnel(pages)
    }
  end

  def landing(limit:)
    drafts = BrandPage.drafts
    in_use = landing_users_in_use
    {
      days: WINDOW.in_days.to_i,
      accounts: drafts.distinct.count(:user_id),
      pages: drafts.count,
      live: BrandPage.published.count,
      made: drafts.where(created_at: @window).count,
      views: PageView.where(visited_at: @window).count,
      in_use: in_use.size,
      paying: money_line(Subscription.paying.where(user_id: drafts.select(:user_id))),
      paying_in_use: money_line(Subscription.paying.where(user_id: in_use)),
      customers: customer_rows(Subscription.paying.where(user_id: in_use), limit)
    }
  end

  private

  def custom_goal
    @custom_goal ||= ENV["EARNING_PAGES_GOAL"].to_s.gsub(/[^\d]/, "").to_i.then { |n| n.positive? ? n : nil }
  end

  def goal = custom_goal || DEFAULT_GOAL

  # Membership invoices that were paid and not fully refunded. A row can exist
  # before its invoice is known (only the payment intent); those have no
  # membership and no paid_at yet.
  def member_payments(window = nil)
    scope = MembershipPayment.joins(:membership).where.not(paid_at: nil)
                             .where("membership_payments.amount_cents > membership_payments.refunded_cents")
    window ? scope.where(paid_at: window) : scope
  end

  # The pages that took money in `window`, or ever when there is none.
  def profile_ids_paid_in(window = nil)
    supports = window ? Support.paid.where(paid_at: window) : Support.paid
    (supports.distinct.pluck(:profile_id) + member_payments(window).distinct.pluck("memberships.profile_id")).uniq
  end

  def earning_profile_ids
    @earning_profile_ids ||= profile_ids_paid_in(@window)
  end

  def earning_user_ids
    @earning_user_ids ||= Profile.where(id: earning_profile_ids).pluck(:user_id)
  end

  # From making a page to being paid. Fans get a private page too, so only
  # creators' pages count as made.
  def funnel(earning)
    pages = Profile.where(user_id: User.creators.select(:id))
    ready = pages.where(user_id: CreatorAccount.where(charges_enabled: true, details_submitted: true).select(:user_id))
    {
      pages: pages.count,
      taking_payments: ready.where(id: SupportPage.where(enabled: true).select(:profile_id))
                            .or(ready.where(id: MembershipTier.where(active: true).select(:profile_id))).count,
      ever_paid: profile_ids_paid_in.size,
      earning: earning
    }
  end

  # Accounts that used a landing page in the window: edited one, or a live one
  # got views. Views belong to a page's published copy (BrandPage#publish!).
  def landing_users_in_use
    edited = BrandPage.where(updated_at: @window).distinct.pluck(:user_id)
    viewed = BrandPage.published.where(id: PageView.where(visited_at: @window).select(:brand_page_id)).distinct.pluck(:user_id)
    (edited + viewed).uniq
  end

  def money_line(scope)
    { customers: scope.distinct.count(:user_id), mrr_cents: scope.sum(:mrr_cents).to_i }
  end

  # The paying customers who use landing pages, most revenue first: the people
  # to talk to before landing pages change.
  def customer_rows(scope, limit)
    mrr = scope.group(:user_id).order(Arel.sql("SUM(subscriptions.mrr_cents) DESC"), :user_id).limit(limit).sum(:mrr_cents)
    return [] if mrr.empty?

    ids = mrr.keys
    users = User.includes(:profile).where(id: ids).index_by(&:id)
    subscriptions = Subscription.paying.includes(:plans).where(user_id: ids).order(mrr_cents: :desc).group_by(&:user_id)
    pages = BrandPage.drafts.where(user_id: ids).group(:user_id).count
    live = BrandPage.published.where(user_id: ids).group(:user_id).count
    views = PageView.joins(:brand_page).where(visited_at: @window, brand_pages: { user_id: ids }).group("brand_pages.user_id").count
    edited = BrandPage.where(user_id: ids).group(:user_id).maximum(:updated_at)
    earning = earning_user_ids.to_set

    mrr.map do |user_id, cents|
      user = users.fetch(user_id)
      subscription = subscriptions.fetch(user_id).first
      {
        user_id: user_id,
        email: user.email,
        name: user.profile&.display_name.presence || user.email.to_s.split("@").first,
        handle: user.profile&.handle,
        plan: subscription.plan&.name.to_s.downcase.presence || "paid",
        interval: subscription.interval,
        mrr_cents: cents.to_i,
        pages: pages[user_id].to_i,
        live: live[user_id].to_i,
        views: views[user_id].to_i,
        last_edited_at: edited[user_id]&.iso8601,
        earning_page: earning.include?(user_id)
      }
    end
  end
end
