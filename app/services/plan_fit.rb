# When a customer runs into a plan limit: say what they hit in plain words,
# when it frees up on its own, and the cheapest plan that covers it — instead
# of "API request limit reached. Do You want to upgrade the plan?".
#
# Allowances per plan as the pricing page sells them (onetime Pricing.tsx).
module PlanFit
  ALLOWANCES = {
    "links" => { "free" => 50, "creator" => 300, "influencer" => 1_000, "business" => 3_000 },
    "qr_codes" => { "free" => 50, "creator" => 300, "influencer" => 1_000, "business" => 3_000 },
    "brand_pages" => { "free" => 1, "creator" => 3, "influencer" => 10, "business" => 30 },
    "campaigns" => { "free" => 3, "creator" => 10, "influencer" => 30, "business" => 100 }
  }.freeze

  NOUNS = { "links" => "links", "qr_codes" => "QR codes", "brand_pages" => "pages", "campaigns" => "campaigns" }.freeze
  MONTHLY = %w[links qr_codes brand_pages].freeze

  module_function

  # => { error:, upgrade: true, limit: { resource:, used:, allowed:, frees_up_on: }, suggestion: {...} | nil }
  def limit_reached(user, resource, used:, allowed:, frees_up_at: nil)
    resource = resource.to_s
    tier = PlanEntitlements.tier(user)
    noun = NOUNS.fetch(resource, resource.tr("_", " "))
    suggestion = suggestion_for(tier, resource)

    sentence =
      if MONTHLY.include?(resource)
        "You've made all #{allowed} #{noun} included in #{tier.capitalize} this month."
      else
        "You have #{used} #{noun}, the most #{tier.capitalize} includes."
      end
    sentence += " #{suggestion[:label]} gives you #{suggestion[:allowance]} for #{money(suggestion[:month_cents])} a month." if suggestion
    sentence += " Or wait — one frees up on #{frees_up_at.strftime("%B %-d")}." if frees_up_at && MONTHLY.include?(resource)

    {
      error: sentence,
      upgrade: true,
      limit: { resource: resource, used: used, allowed: allowed, frees_up_on: frees_up_at&.to_date&.iso8601 },
      suggestion: suggestion
    }
  end

  # The next plan up that actually gives more of this.
  def suggestion_for(tier, resource)
    allowances = ALLOWANCES[resource]
    return nil unless allowances

    current = allowances.fetch(tier, 0)
    better = PlanCatalog::TIERS.find { |plan| allowances.fetch(plan, 0) > current && PlanCatalog::TIERS.index(plan) > (PlanCatalog::TIERS.index(tier) || -1) }
    return nil unless better

    {
      plan: better,
      label: better.capitalize,
      allowance: "#{ActiveSupport::NumberHelper.number_to_delimited(allowances[better])} #{NOUNS.fetch(resource, resource)}#{MONTHLY.include?(resource) ? " a month" : ""}",
      month_cents: PlanCatalog.price_cents(better, "month"),
      year_cents: PlanCatalog.price_cents(better, "year"),
      year_savings_cents: PlanCatalog.annual_savings_cents(better)
    }
  end

  # When the oldest item in the rolling 30 days drops out of the count.
  def frees_up_at(plan, logable_type)
    oldest = plan.api_requests.where(logable_type: logable_type).where("created_at >= ?", 30.days.ago).minimum(:created_at)
    oldest && oldest + 30.days
  end

  def money(cents)
    dollars = cents.to_i / 100.0
    dollars == dollars.round ? "$#{dollars.round}" : format("$%.2f", dollars)
  end
end
