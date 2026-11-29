# thin.ly's list prices, in cents, as the pricing page shows them
# (onetime/src/components/pricing/plans.ts). A year is twelve months at the
# monthly price rounded down to whole dollars — $7, $24 and $82 a month — a
# little more than two months free (owner, 2026-11-28; it was $90, $290 and
# $990 before).
#
# Stripe stays the source of truth for what a customer is charged: its yearly
# prices (lookup keys creator_year, influencer_year, business_year) must match
# this table. This table is what the server falls back to when Stripe's amount
# is not at hand (an older event, a backfill) and what it quotes in offers and
# upgrade prompts.
module PlanCatalog
  PRICES = {
    "creator" => { "month" => 900, "year" => 8_400 },
    "influencer" => { "month" => 2_900, "year" => 28_800 },
    "business" => { "month" => 9_900, "year" => 98_400 }
  }.freeze

  TIERS = PRICES.keys.freeze

  module_function

  def known?(plan_name)
    PRICES.key?(plan_name.to_s.downcase)
  end

  # The list price as a monthly amount: $84/year is 700.
  def monthly_cents(plan_name, interval)
    prices = PRICES[plan_name.to_s.downcase]
    return 0 unless prices

    interval.to_s == "year" ? (prices["year"] / 12.0).round : prices["month"]
  end

  def price_cents(plan_name, interval)
    PRICES.dig(plan_name.to_s.downcase, interval.to_s == "year" ? "year" : "month").to_i
  end

  # The Stripe price lookup key the pricing page sends: "creator", "creator_year".
  def lookup_key(plan_name, interval)
    name = plan_name.to_s.downcase
    interval.to_s == "year" ? "#{name}_year" : name
  end

  # What a year on monthly billing costs more than a year on annual: 12 x $9 - $84.
  def annual_savings_cents(plan_name)
    prices = PRICES[plan_name.to_s.downcase]
    return 0 unless prices

    (prices["month"] * 12) - prices["year"]
  end
end
