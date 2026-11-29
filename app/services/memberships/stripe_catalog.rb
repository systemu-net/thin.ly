module Memberships
  # The Stripe products and prices memberships are sold with, on the creator's
  # own connected account. Made the first time someone joins, never while a
  # creator sets tiers up, and reused after that. Idempotency keys make a retry
  # find the same object instead of making a second.
  module StripeCatalog
    module_function

    # => the Stripe price id for this tier as it is now.
    def tier_price!(tier, account)
      tier.with_lock do
        unless tier.stripe_product_id
          product = Stripe::Product.create(
            { name: product_name(tier), metadata: { kind: "membership_tier", tier_id: tier.id.to_s } },
            { stripe_account: account.stripe_account_id, idempotency_key: "thinly-tier-product-#{tier.id}" }
          )
          tier.update!(stripe_product_id: product.id)
        end
        return tier.stripe_price_id if tier.stripe_price_id.present? && tier.stripe_price_key == tier.price_key

        price = Stripe::Price.create(
          {
            product: tier.stripe_product_id, unit_amount: tier.price_cents, currency: tier.currency.downcase,
            recurring: { interval: tier.interval }, metadata: { kind: "membership_tier", tier_id: tier.id.to_s }
          },
          { stripe_account: account.stripe_account_id, idempotency_key: "thinly-tier-price-#{tier.id}-#{tier.price_key}" }
        )
        old = tier.stripe_price_id
        tier.update!(stripe_price_id: price.id, stripe_price_key: tier.price_key)
        retire_price(old, account) if old
        price.id
      end
    end

    # The one product "Make this monthly" charges against; each supporter's
    # amount is its own price, made inline at checkout.
    def monthly_product!(page, account)
      page.with_lock do
        return page.stripe_monthly_product_id if page.stripe_monthly_product_id.present?

        product = Stripe::Product.create(
          { name: "Monthly support for @#{page.profile.handle}", metadata: { kind: "monthly_support" } },
          { stripe_account: account.stripe_account_id, idempotency_key: "thinly-monthly-product-#{page.id}" }
        )
        page.update!(stripe_monthly_product_id: product.id)
        product.id
      end
    end

    # A renamed tier keeps its product; Stripe's receipts and portal show the
    # new name. Best effort: a failure here never blocks the rename.
    def rename!(tier)
      return unless tier.stripe_product_id

      account = tier.profile.user.creator_account
      return unless account

      Stripe::Product.update(tier.stripe_product_id, { name: product_name(tier) }, { stripe_account: account.stripe_account_id })
    rescue Stripe::StripeError => e
      Rails.logger.warn("[Memberships] tier #{tier.id} rename not sent to Stripe: #{e.message}")
    end

    def product_name(tier) = "#{tier.name} (@#{tier.profile.handle})"

    # Members already on the old price keep it; nobody new can be sold it.
    def retire_price(price_id, account)
      Stripe::Price.update(price_id, { active: false }, { stripe_account: account.stripe_account_id })
    rescue Stripe::StripeError => e
      Rails.logger.warn("[Memberships] old price #{price_id} not retired: #{e.message}")
    end
  end
end
