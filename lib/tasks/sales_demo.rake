# A local book of business for the sales cockpit: paying customers (some
# healthy, some failing cards, some about to cancel, some gone quiet), a month
# of new revenue, upgrades and churn, free accounts showing buying signals, and
# a sales rep who referred some of them.
#
#   bin/rails thinly:demo:sales         # create (or rebuild) it
#   bin/rails thinly:demo:sales_reset   # remove it again
#
# Development only. Every customer is a synthetic address on sales-demo.thinly.test
# with a placeholder Stripe id; nothing reaches Stripe, no email is sent, no job
# is queued. Sign in as the rep with the address and password below.
require "active_support/testing/time_helpers"

namespace :thinly do
  namespace :demo do
    SALES_REP_EMAIL = "rep@thinly.test".freeze
    SALES_REP_PASSWORD = "thinly-sales-2026".freeze
    SALES_DEMO_DOMAIN = "sales-demo.thinly.test".freeze

    desc "Create (or rebuild) a local book of customers for the sales cockpit"
    task sales: :environment do
      abort "thinly:demo is for development only." if Rails.env.production?

      Rake::Task["thinly:demo:sales_reset"].invoke
      seeder = SalesDemoSeeder.new(rep_email: SALES_REP_EMAIL, rep_password: SALES_REP_PASSWORD, domain: SALES_DEMO_DOMAIN)
      seeder.call
      puts "Sales demo ready. Sign in as #{SALES_REP_EMAIL} (password is in lib/tasks/sales_demo.rake) and open /sales."
      puts "  #{seeder.summary}"
    end

    desc "Remove the local sales demo"
    task sales_reset: :environment do
      abort "thinly:demo is for development only." if Rails.env.production?

      users = User.where("email LIKE ?", "%@#{SALES_DEMO_DOMAIN}").or(User.where(email: SALES_REP_EMAIL))
      count = users.count
      users.find_each do |user|
        user.update_columns(stripe_id: nil) # a placeholder id must never reach Stripe
        user.destroy!
      end
      AccountEvent.where(user_id: nil).where("properties ->> 'demo' = 'sales'").delete_all
      puts "Removed #{count} sales demo #{"account".pluralize(count)}." if count.positive?
    end
  end
end

# Kept out of app/ on purpose: it exists only for the rake task above.
class SalesDemoSeeder
  include ActiveSupport::Testing::TimeHelpers

  FIRST = %w[Ava Ben Chloe Diego Emma Farah Gus Hana Ivan Jade Kofi Lena Mateo Nina Omar Priya Quinn Rosa Sam Tara
             Uma Vik Wes Xena Yara Zoe Alma Bao Cyra Dev Elif Finn Gia Hugo Iris Jon Kira Leo Mia].freeze
  BUSINESS = [ "Bakery", "Barber Co", "Yoga Studio", "Coffee Bar", "Dental", "Florist", "Gym", "Bookshop", "Tattoo",
               "Food Truck", "Realty", "Pet Spa", "Bike Shop", "Taqueria", "Studio" ].freeze

  def initialize(rep_email:, rep_password:, domain:)
    @rep_email = rep_email
    @rep_password = rep_password
    @domain = domain
    @random = Random.new(7)
    @n = 0
  end

  def call
    @rep = create_account(email: @rep_email, password: @rep_password, handle: "maria", name: "Maria Ortiz", role: "sales")
    @rep.update_columns(last_seen_at: 10.minutes.ago)

    existing_customers
    new_this_month
    changed_plans
    at_risk
    churned_this_month
    hot_leads
    fresh_signups
    self
  end

  def summary
    cockpit = SalesCockpit.call
    "MRR #{dollars(cockpit[:revenue][:mrr_cents])} from #{cockpit[:revenue][:paying_customers]} paying customers, " \
      "#{cockpit[:save_list].size} to save, #{cockpit[:leads].size} leads, net #{dollars(cockpit[:movements][:net_mrr_cents])} in 30 days."
  end

  private

  # Paying before the ledger existed: recorded once by the backfill.
  def existing_customers
    [ %w[business year], %w[business month], %w[influencer year], %w[influencer month], %w[creator year], %w[creator month],
      %w[influencer month], %w[creator month], %w[creator month], %w[business year] ].each do |plan, interval|
      user = customer(plan: plan, interval: interval, since: rand_days(120, 300).days.ago, record: false)
      healthy(user)
    end
    RevenueLedger.backfill!
  end

  def new_this_month
    [ %w[creator month 3], %w[creator year 6], %w[influencer month 9], %w[creator month 12], %w[business year 15],
      %w[creator month 18], %w[influencer year 22], %w[creator month 26] ].each do |plan, interval, ago|
      healthy(customer(plan: plan, interval: interval, since: ago.to_i.days.ago))
    end
    # Two of maria's referrals are paying.
    %w[creator influencer].each_with_index do |plan, i|
      user = customer(plan: plan, interval: "month", since: (5 + i * 7).days.ago, ref: "maria")
      healthy(user)
    end
  end

  def changed_plans
    up = customer(plan: "creator", interval: "month", since: 70.days.ago)
    move(up, plan: "influencer", interval: "month", at: 8.days.ago)
    healthy(up)
    down = customer(plan: "business", interval: "month", since: 90.days.ago)
    move(down, plan: "influencer", interval: "month", at: 4.days.ago)
    healthy(down)
  end

  def at_risk
    # Failing cards.
    [ %w[business month], %w[creator month], %w[influencer year] ].each do |plan, interval|
      user = customer(plan: plan, interval: interval, since: rand_days(40, 200).days.ago, status: "past_due")
      healthy(user, seen: rand_days(1, 6).days.ago)
    end
    # Cancellations scheduled for the end of the period.
    [ %w[influencer month 9], %w[creator month 17] ].each do |plan, interval, ends_in|
      user = customer(plan: plan, interval: interval, since: 100.days.ago)
      user.thinly_subscription.update_columns(cancel_at_period_end: true, current_period_end: ends_in.to_i.days.from_now)
      healthy(user, seen: 3.days.ago)
    end
    # Gone quiet.
    [ 21, 38 ].each do |idle|
      user = customer(plan: "creator", interval: "month", since: 150.days.ago)
      link = add_link(user, created: (idle + 10).days.ago)
      add_clicks(link, count: 25, ago: 15.days, days: 12)
      user.update_columns(last_seen_at: idle.days.ago)
    end
    # Clicks falling away.
    user = customer(plan: "business", interval: "month", since: 200.days.ago)
    link = add_link(user, created: 120.days.ago)
    add_clicks(link, count: 240, ago: 15.days, days: 13)
    add_clicks(link, count: 31, days: 13)
    user.update_columns(last_seen_at: 2.days.ago)
  end

  def churned_this_month
    [ [ "creator", "canceled", "too_expensive", 11 ], [ "influencer", "canceled", "unused", 19 ],
      [ "creator", "failed_payment", nil, 6 ] ].each do |plan, cause, feedback, ago|
      user = customer(plan: plan, interval: "month", since: 120.days.ago)
      subscription = user.thinly_subscription
      previous = cause == "failed_payment" ? "past_due" : "active"
      subscription.update_columns(status: "canceled", subscription_id: nil)
      RevenueLedger.apply!(subscription, mrr_cents: 0, status: "canceled", previous_status: previous, at: ago.days.ago,
                                         properties: { cancellation_reason: cause == "failed_payment" ? "payment_failed" : "cancellation_requested",
                                                       feedback: feedback, plan: plan.capitalize }.compact)
      subscription.plan.update!(Plan::DEFAULT_PLAN)
    end
  end

  def hot_leads
    at_limit = free_account(since: 20.days.ago, seen: 1.day.ago)
    use_quota(at_limit, 50)
    near = free_account(since: 35.days.ago, seen: 2.days.ago, ref: "maria")
    use_quota(near, 44)

    earner = free_account(since: 60.days.ago, seen: 1.day.ago, name: "Lena makes pottery")
    page = earner.profile.create_support_page!(enabled: true)
    CreatorAccount.create!(user: earner, stripe_account_id: "acct_salesdemo_#{earner.id}", charges_enabled: true, payouts_enabled: true,
                           details_submitted: true, country: "US", default_currency: "USD")
    [ 15_000, 22_000, 9_000, 18_000 ].each_with_index do |cents, i|
      Support.create!(support_page: page, profile: earner.profile, user: earner, amount_cents: cents, currency: "USD", quantity: 1,
                      platform_fee_cents: (cents * 0.05).round, status: "paid", paid_at: (i * 6 + 2).days.ago,
                      supporter_name: FIRST.sample(random: @random), stripe_checkout_session_id: "cs_salesdemo_#{earner.id}_#{i}")
    end

    marketer = free_account(since: 25.days.ago, seen: 4.hours.ago, name: "Tara's Taqueria")
    LinkCampaign.create!(user: marketer, name: "Taco Tuesday launch", goal: "signups", budget_cents: 50_000, launched_at: 6.days.ago)

    viral = free_account(since: 45.days.ago, seen: 1.day.ago)
    add_clicks(add_link(viral, created: 30.days.ago), count: 1_450, days: 13)
  end

  # The top of the funnel: new accounts that got some or none of the way.
  def fresh_signups
    12.times do |i|
      user = free_account(since: rand_days(1, 29).days.ago, seen: nil, ref: i < 2 ? "maria" : nil)
      next if i.odd?

      link = add_link(user, created: rand_days(0, 3).days.ago)
      add_clicks(link, count: rand_days(1, 8), days: 3) if (i % 4).zero?
    end
  end

  # ── builders ────────────────────────────────────────────────────────────────

  def create_account(email:, password: SecureRandom.hex(16), handle: nil, name: nil, role: "member", ref: nil)
    @n += 1
    user = User.new(email: email, password: password, terms_accepted: true, stripe_id: "cus_salesdemo_#{@n}", role: role)
    user.signup_attribution = { "source" => "ref", "params" => { "ref" => ref } } if ref
    user.define_singleton_method(:generate_default_avatar) { true }
    user.define_singleton_method(:send_created_email) { true }
    user.save!
    user.profile.update!(handle: handle) if handle
    user.profile.update!(display_name: name) if name
    user
  end

  def customer(plan:, interval:, since:, status: "active", record: true, ref: nil)
    name = "#{FIRST[@n % FIRST.size]}'s #{BUSINESS[@n % BUSINESS.size]}"
    user = create_account(email: "customer#{@n + 1}@#{@domain}", name: name, ref: ref)
    user.update_columns(created_at: since - 3.days)
    subscription = user.thinly_subscription
    subscription.update_columns(status: status, interval: interval, subscription_id: "sub_salesdemo_#{user.id}",
                                current_period_start: since, current_period_end: since + (interval == "year" ? 1.year : 1.month))
    subscription.plan.update!(name: plan.capitalize)
    if record
      RevenueLedger.apply!(subscription, mrr_cents: PlanCatalog.monthly_cents(plan, interval), status: status, at: since,
                                         properties: { plan: plan.capitalize, interval: interval, demo: "sales" })
    end
    user
  end

  def free_account(since:, seen:, ref: nil, name: nil)
    user = create_account(email: "free#{@n + 1}@#{@domain}", name: name, ref: ref)
    user.update_columns(created_at: since, last_seen_at: seen)
    user
  end

  def move(user, plan:, interval:, at:)
    subscription = user.thinly_subscription
    subscription.update_columns(interval: interval)
    subscription.plan.update!(name: plan.capitalize)
    RevenueLedger.apply!(subscription, mrr_cents: PlanCatalog.monthly_cents(plan, interval), status: subscription.status, at: at,
                                       properties: { plan: plan.capitalize, interval: interval, demo: "sales" })
  end

  def healthy(user, seen: rand_days(0, 4).days.ago)
    link = add_link(user, created: rand_days(5, 60).days.ago)
    add_clicks(link, count: rand_days(40, 160), ago: 14.days, days: 14)
    add_clicks(link, count: rand_days(40, 160), days: 14)
    user.update_columns(last_seen_at: seen)
  end

  def add_link(user, created:)
    link = user.links.create!(original_url: "https://#{user.profile.handle}.example.com/menu", title: "Menu")
    link.update_columns(created_at: created)
    link
  end

  def add_clicks(link, count:, ago: 0.days, days: 1)
    now = Time.current - ago
    rows = Array.new(count) do |i|
      at = now - (i % days).days - @random.rand(0..86_000).seconds
      { link_id: link.id, is_bot: false, created_at: at, updated_at: at, source: "direct", country: "US", device_type: "mobile" }
    end
    rows.each_slice(1_000) { |slice| Click.insert_all(slice) }
  end

  def use_quota(user, count)
    link = add_link(user, created: 10.days.ago)
    rows = Array.new(count) do |i|
      at = (i % 25).days.ago
      { plan_id: user.plan.id, logable_type: "Link", logable_id: link.id, created_at: at, updated_at: at }
    end
    ApiRequest.insert_all(rows)
  end

  def rand_days(low, high)
    @random.rand(low..high)
  end

  def dollars(cents)
    format("$%.2f", cents / 100.0)
  end
end
