# frozen_string_literal: true

module StripeSplit
  # Copies thin.ly's products and prices to its own account, together with the
  # cancel-offer coupon and a billing-portal configuration.
  #
  # Products keep the metadata that sets plan limits (name, links, qr_codes,
  # brand_pages, campaigns: Api::V1::WebhooksController#sync_subscription).
  # Prices keep their amounts, intervals and lookup keys. Every price is copied,
  # archived ones too, because customers on an older price keep paying it after
  # the move (today's yearly customers on $90/$290/$990, for instance). Each copy
  # names its original in metadata["copied_from"], which is how the move finds
  # the new price for an old one, and how a rerun skips what is already there.
  #
  # Copies stay active even when their original is archived: Stripe creates a
  # subscription only on an active price and product, and the move creates one
  # for every customer still on an old price. Those copies get no lookup key,
  # so checkout never offers them, and archive_after_move archives them once
  # every subscription has moved.
  class Catalog
    # thin.ly's plan products carry these; LevelCode's never do.
    PLAN_METADATA = %w[links qr_codes].freeze

    PORTAL_FEATURES = {
      invoice_history: { enabled: true },
      payment_method_update: { enabled: true },
      # Cancelling goes through thin.ly's own flow, which asks why and makes offers.
      subscription_cancel: { enabled: false }
    }.freeze

    Result = Struct.new(:products, :prices, :skipped, :portal_configuration, keyword_init: true)

    def initialize(apply:, out: $stdout)
      @apply = apply
      @out = out
      @result = Result.new(products: 0, prices: 0, skipped: [], portal_configuration: nil)
    end

    def call
      source_account, target_account = StripeSplit.accounts!
      say "From #{StripeSplit.label(source_account)} to #{StripeSplit.label(target_account)}" \
          " (#{StripeSplit.mode(StripeSplit.target_opts[:api_key])})#{@apply ? "" : " — dry run"}"

      copied_products = copied_index(Stripe::Product.list({ limit: 100 }, target).auto_paging_each)
      copied_prices = copied_index(all_prices(target))

      levelcode_products = levelcode_product_ids
      Stripe::Product.list({ limit: 100 }, source).auto_paging_each do |product|
        next if levelcode_products.include?(product.id)
        next skip(product.id, "#{product.name}: no plan-limit metadata, left behind") unless plan_product?(product)

        new_product_id = copied_products[product.id] || copy_product(product)
        all_prices(source, product: product.id).each do |price|
          next if copied_prices[price.id]

          copy_price(price, new_product_id)
        end
      end

      copy_coupon
      @result.portal_configuration = portal_configuration
      @result
    end

    # Check the actual checkout lookup keys, not just migration metadata.
    def self.verify_destination!
      target = StripeSplit.target_opts
      keys = PlanCatalog::PRICES.flat_map do |tier, intervals|
        intervals.map { |interval, cents| [ PlanCatalog.lookup_key(tier, interval), [ interval, cents ] ] }
      end.to_h
      prices = Stripe::Price.list({ active: true, lookup_keys: keys.keys, limit: 100, expand: [ "data.product" ] }, target)
                            .auto_paging_each.index_by(&:lookup_key)
      keys.each do |key, (interval, cents)|
        price = prices[key]
        unless price && price.product.active && price.currency == "usd" && price.unit_amount == cents &&
               price.recurring&.interval == interval && price.recurring.interval_count == 1
          raise Error, "Check #{key}: expected an active USD #{interval}ly price of #{cents} cents."
        end
      end

      portals = Stripe::BillingPortal::Configuration.list({ active: true, limit: 100 }, target).auto_paging_each
      portal = portals.find { |item| item.metadata[:created_by] == CREATED_BY }
      raise Error, "Missing the active thin.ly billing portal." unless portal
      if StripeAccounts.split? && ENV["STRIPE_PORTAL_CONFIGURATION"] != portal.id
        raise Error, "STRIPE_PORTAL_CONFIGURATION does not match the new thin.ly portal."
      end
      PORTAL_FEATURES.each do |feature, expected|
        unless StripeFields.value(portal, :features, feature, :enabled) == expected[:enabled]
          raise Error, "Check #{feature} in the thin.ly billing portal."
        end
      end
    end

    # old price id → new price id, from the copies in thin.ly's account that can
    # still take a new subscription: the active ones.
    def self.price_map(target_opts = StripeSplit.target_opts)
      Stripe::Price.list({ limit: 100, active: true }, target_opts).auto_paging_each.each_with_object({}) do |price, map|
        original = price.metadata.to_h.transform_keys(&:to_s)[COPIED_FROM]
        map[original] = price.id if original.present?
      end
    end

    # After every subscription has moved: archive the copies of prices and
    # products that are archived in today's account. Subscriptions on them keep
    # renewing; nobody new can buy them. Refuses while any thin.ly subscription
    # is still on today's account, since moving it may need one of them.
    def self.archive_after_move(apply:, out: $stdout)
      StripeSplit.accounts!
      left = Reconcile.new(since: Time.current, out: out).still_on_old_account
      if left.any?
        raise Error, "#{left.size} thin.ly #{"subscription".pluralize(left.size)} still on today's account; " \
                     "move #{left.size == 1 ? "it" : "them"} first, since the move may need these prices."
      end

      target = StripeSplit.target_opts
      # Prices before their products; each list is read in full before anything changes.
      [ Stripe::Price, Stripe::Product ].sum do |kind|
        marked = kind.list({ limit: 100, active: true }, target).auto_paging_each.select do |object|
          object.metadata.to_h.transform_keys(&:to_s)[ARCHIVE_AFTER_MOVE] == "true"
        end
        marked.each do |object|
          out.puts "  #{apply ? "archived" : "would archive"} #{kind.name.demodulize.downcase} #{object.id}"
          kind.update(object.id, { active: false }, target) if apply
        end
        marked.size
      end
    end

    private

    def source = StripeSplit.source_opts
    def target = StripeSplit.target_opts

    def say(line) = @out.puts(line)

    def skip(id, why)
      @result.skipped << [ id, why ]
      say "  skip #{id}: #{why}"
    end

    def plan_product?(product)
      metadata = product.metadata.to_h.transform_keys(&:to_s)
      PLAN_METADATA.any? { |key| metadata.key?(key) }
    end

    # Products behind LevelCode's plans, which stay where they are.
    def levelcode_product_ids
      keys = Levelcode::PLANS.map { |plan| plan[:stripe_lookup_key] || plan[:key] }
      Stripe::Price.list({ lookup_keys: keys, limit: 100 }, source).auto_paging_each.map do |price|
        price.product.is_a?(String) ? price.product : price.product.id
      end.to_set
    end

    # Price.list returns active prices unless asked otherwise, so ask for both.
    def all_prices(opts, **filters)
      Stripe::Price.list({ limit: 100, active: true, **filters }, opts).auto_paging_each.to_a +
        Stripe::Price.list({ limit: 100, active: false, **filters }, opts).auto_paging_each.to_a
    end

    def copied_index(objects)
      objects.each_with_object({}) do |object, index|
        original = object.metadata.to_h.transform_keys(&:to_s)[COPIED_FROM]
        index[original] = object.id if original.present?
      end
    end

    def copy_product(product)
      params = {
        name: product.name,
        description: product.try(:description).presence,
        statement_descriptor: product.try(:statement_descriptor).presence,
        unit_label: product.try(:unit_label).presence,
        tax_code: id_of(product.try(:tax_code)),
        metadata: copy_metadata(product)
      }.compact
      say "  product #{product.name} (#{product.id})#{archived_note(product)}"
      @result.products += 1
      return "(new product for #{product.id})" unless @apply

      Stripe::Product.create(params, target).id
    end

    def copy_price(price, new_product_id)
      unless price.try(:billing_scheme).to_s == "per_unit" && price.try(:unit_amount)
        return skip(price.id, "not a simple per-unit price; copy it by hand")
      end

      recurring = price.try(:recurring)
      params = {
        product: new_product_id,
        currency: price.currency,
        unit_amount: price.unit_amount,
        nickname: price.try(:nickname).presence,
        tax_behavior: price.try(:tax_behavior).presence,
        # Lookup keys are unique per account, and only the live price holds one.
        lookup_key: (price.try(:lookup_key).presence if price.active),
        metadata: copy_metadata(price)
      }.compact
      params[:recurring] = { interval: recurring.interval, interval_count: recurring.try(:interval_count) || 1 } if recurring
      say "  price #{price.try(:lookup_key) || price.try(:nickname) || price.id}: #{format_amount(price)}#{archived_note(price)}"
      @result.prices += 1
      return unless @apply

      Stripe::Price.create(params, target)
    end

    # The original's metadata, naming it; a copy of an archived original is
    # marked to be archived once the move is done.
    def copy_metadata(object)
      metadata = object.metadata.to_h.transform_keys(&:to_s).merge(COPIED_FROM => object.id)
      object.active ? metadata : metadata.merge(ARCHIVE_AFTER_MOVE => "true")
    end

    def archived_note(object)
      object.active ? "" : ", archived (its copy stays active until the move is done)"
    end

    # The cancel offer's coupon (SaveOffers), so moved subscriptions keep what
    # is left of it.
    def copy_coupon
      Stripe::Coupon.retrieve(SaveOffers::COUPON_ID, target)
    rescue Stripe::InvalidRequestError
      say "  coupon #{SaveOffers::COUPON_ID}"
      return unless @apply

      Stripe::Coupon.create(
        {
          id: SaveOffers::COUPON_ID, percent_off: SaveOffers::DISCOUNT_PERCENT, duration: "repeating",
          duration_in_months: SaveOffers::DISCOUNT_MONTHS,
          name: "Stay with thin.ly: #{SaveOffers::DISCOUNT_PERCENT}% off #{SaveOffers::DISCOUNT_MONTHS} months"
        },
        target
      )
    end

    # The portal with cancelling turned off (STRIPE_PORTAL_CONFIGURATION).
    def portal_configuration
      existing = Stripe::BillingPortal::Configuration.list({ limit: 100 }, target).auto_paging_each.find do |config|
        config.metadata.to_h.transform_keys(&:to_s)["created_by"] == CREATED_BY
      end
      return existing.id if existing

      say "  billing portal configuration (cancelling off)"
      return nil unless @apply

      origin = SalesMessages.app_origin
      Stripe::BillingPortal::Configuration.create(
        {
          business_profile: { privacy_policy_url: "#{origin}/privacy_policy", terms_of_service_url: "#{origin}/terms" },
          features: PORTAL_FEATURES,
          metadata: { created_by: CREATED_BY }
        },
        target
      ).id
    end

    def id_of(value)
      value.is_a?(String) ? value : value.try(:id)
    end

    def format_amount(price)
      amount = format("%.2f %s", price.unit_amount / 100.0, price.currency.upcase)
      recurring = price.try(:recurring)
      recurring ? "#{amount} per #{recurring.interval}" : amount
    end
  end
end
