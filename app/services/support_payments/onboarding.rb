module SupportPayments
  # Connects a creator's own Stripe account (Connect, Standard accounts).
  #
  # The Stripe account is created once per user and reused for every later
  # visit to onboarding. Whether it can take money is never assumed: it is read
  # back from Stripe (#refresh!) and cached on the CreatorAccount row.
  class Onboarding
    def initialize(user)
      @user = user
    end

    # A fresh, single-use Stripe onboarding URL for this creator.
    def link_url
      account = find_or_create_account
      # The creator's page in the app is /earnings — NOT /support, which is
      # seven alphanumeric characters and would be read as a short-link code.
      link = Stripe::AccountLink.create(
        account: account.stripe_account_id,
        refresh_url: "#{SupportPayments.app_host}/earnings?connect=refresh",
        return_url: "#{SupportPayments.app_host}/earnings?connect=done",
        type: "account_onboarding"
      )
      link.url
    rescue Stripe::StripeError => e
      Rails.logger.error("[Support] onboarding link for user #{@user.id} failed: #{e.class}: #{e.message}")
      raise Unavailable, "We could not reach Stripe to start onboarding. Try again in a moment."
    end

    # Re-reads the account from Stripe. Returns the CreatorAccount, or nil when
    # the creator has not started connecting.
    def refresh!
      account = @user.creator_account or return nil

      account.sync_from!(Stripe::Account.retrieve(account.stripe_account_id))
      adopt_account_currency(account)
      account
    rescue Stripe::StripeError => e
      Rails.logger.error("[Support] account refresh for user #{@user.id} failed: #{e.class}: #{e.message}")
      raise Unavailable, "We could not reach Stripe to check your account. Try again in a moment."
    end

    private

    def find_or_create_account
      existing = @user.creator_account
      return existing if existing

      stripe_account = Stripe::Account.create(
        { type: "standard", email: @user.email, metadata: { user_id: @user.id.to_s } },
        { idempotency_key: "thinly-support-account-#{@user.id}" }
      )
      @user.create_creator_account!(stripe_account_id: stripe_account.id)
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      # Two onboarding clicks at once: the other request won, and Stripe's
      # idempotency key means both were handed the same account.
      @user.reload_creator_account or raise
    end

    # A creator in Berlin should not find their page pricing coffee in dollars.
    # The first time Stripe tells us the account's currency — and only while
    # the page still has the untouched default and no support — adopt it.
    def adopt_account_currency(account)
      currency = account.default_currency
      return unless LinkCampaign::CURRENCIES.include?(currency)

      page = @user.profile&.support_page
      return if page.nil? || page.currency == currency || page.currency != "USD" || page.supports.exists?

      page.update(currency: currency)
    end
  end
end
