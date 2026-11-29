# Reads fields from Stripe objects across API versions. thin.ly pins
# "2026-01-28.clover" (config/initializers/stripe.rb), where some fields moved:
# a subscription's period end sits on its items, and an invoice names its
# subscription under `parent.subscription_details`. The stripe gem (13.x) has
# no typed fields, so each reader accepts the newer place and the older one.
module StripeFields
  module_function

  # value(obj, :a, :b) is obj.a.b, or nil when any step is missing. Works on
  # Stripe objects (whose [] answers nil for a missing field) and plain hashes.
  def value(object, *path)
    path.reduce(object) do |current, key|
      case current
      when nil then break nil
      when Hash then current.key?(key) ? current[key] : current[key.to_s]
      when Stripe::StripeObject then current[key]
      end
    end
  end

  def period_end(subscription)
    value(subscription, :current_period_end) ||
      Array(value(subscription, :items, :data)).filter_map { |item| value(item, :current_period_end) }.max
  end

  def invoice_subscription(invoice)
    value(invoice, :subscription) || value(invoice, :parent, :subscription_details, :subscription)
  end

  def invoice_payment_intent(invoice)
    value(invoice, :payment_intent)
  end

  def metadata(object)
    value(object, :metadata) || {}
  end
end
