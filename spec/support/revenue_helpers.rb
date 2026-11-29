# Builders for the revenue ledger, the sales cockpit and the retention features.
module RevenueHelpers
  # A thin.ly customer paying `plan` right now, recorded in the ledger as new
  # revenue `at` the given time. Returns the user.
  def paying_customer(plan: "creator", interval: "month", status: "active", at: 40.days.ago, **user_attributes)
    user = create(:user, **user_attributes)
    subscription = user.thinly_subscription
    subscription.update_columns(
      status: status, interval: interval, subscription_id: "sub_#{SecureRandom.hex(6)}",
      current_period_start: at, current_period_end: at + 1.month
    )
    subscription.plan.update!(name: plan.capitalize)
    RevenueLedger.apply!(subscription, mrr_cents: PlanCatalog.monthly_cents(plan, interval), status: status, at: at)
    user.reload
  end

  # `count` human (or bot) clicks on a fresh link of `user`, spread over `days` ending `ago`.
  def clicks_for(user, count:, ago: 0.days, days: 1, bot: false)
    link = user.links.create!(original_url: "https://example.com/#{SecureRandom.hex(4)}")
    rows = Array.new(count) do |i|
      at = Time.current - ago - ((i % days) * 1.day) - 1.minute
      { link_id: link.id, is_bot: bot, created_at: at, updated_at: at, source: "direct" }
    end
    Click.insert_all(rows) if rows.any?
    link
  end
end

RSpec.configure do |config|
  config.include RevenueHelpers
  config.include ActiveSupport::Testing::TimeHelpers
end
