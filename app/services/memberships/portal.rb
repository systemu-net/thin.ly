module Memberships
  # Members manage their own membership in Stripe's customer portal, on the
  # creator's account (CREATOR_PAGES.md §3): change card, see invoices, cancel
  # at the end of the period. The portal's settings are made on that account
  # the first time a member needs them.
  module Portal
    module_function

    def url_for(membership, return_url:)
      account = membership.profile.user.creator_account
      raise Unavailable, "This creator's payments aren't set up any more." unless account && membership.stripe_customer_id.present?

      Stripe::BillingPortal::Session.create(
        { customer: membership.stripe_customer_id, return_url: return_url, configuration: configuration!(account) },
        { stripe_account: account.stripe_account_id }
      ).url
    rescue Stripe::StripeError => e
      Rails.logger.error("[Membership #{membership.id}] portal failed: #{e.class}: #{e.message}")
      raise Unavailable, "Managing memberships is unavailable right now. Try again in a moment."
    end

    def configuration!(account)
      account.with_lock do
        return account.stripe_portal_configuration_id if account.stripe_portal_configuration_id.present?

        configuration = Stripe::BillingPortal::Configuration.create(
          {
            business_profile: { headline: "Manage your membership" },
            features: {
              customer_update: { enabled: true, allowed_updates: %w[email] },
              invoice_history: { enabled: true },
              payment_method_update: { enabled: true },
              subscription_cancel: { enabled: true, mode: "at_period_end" }
            }
          },
          { stripe_account: account.stripe_account_id, idempotency_key: "thinly-portal-#{account.id}" }
        )
        account.update!(stripe_portal_configuration_id: configuration.id)
        configuration.id
      end
    end
  end
end
