# Gives subscriptions that were already paying when the revenue ledger shipped
# their monthly value, so the sales cockpit's MRR is right from the first day.
#
#   bin/rails revenue:backfill               # list prices (no Stripe calls)
#   FROM_STRIPE=1 bin/rails revenue:backfill # exact amounts, one Stripe read each
#
# Safe to run more than once: only paying subscriptions still at 0 are touched.
namespace :revenue do
  desc "Record what already-paying thin.ly subscriptions are worth per month"
  task backfill: :environment do
    amounts = {}
    if ENV["FROM_STRIPE"] == "1"
      Subscription.where(product: RevenueLedger::PRODUCT, status: RevenueLedger::PAYING_STATUSES, mrr_cents: 0)
                  .where.not(subscription_id: nil).find_each do |subscription|
        item = Stripe::Subscription.retrieve(subscription.subscription_id).items.data.first
        cents = RevenueLedger.stripe_item_monthly_cents(item)
        amounts[subscription.id] = cents if cents
      rescue Stripe::StripeError => e
        warn "subscription #{subscription.id}: #{e.message} — falling back to the list price"
      end
    end

    events = RevenueLedger.backfill!(amounts: amounts)
    total = events.sum(&:mrr_after_cents)
    puts "Recorded #{events.size} paying #{"subscription".pluralize(events.size)} worth $#{format("%.2f", total / 100.0)} a month."
  end
end
