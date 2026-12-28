# frozen_string_literal: true

module SupportPayments
  # Only creator onboarding uses Accounts v2. Keep the SDK defaults for plan
  # billing, LevelCode, direct charges and their snapshot webhooks unchanged.
  class ConnectAccounts
    API_VERSION = "2026-12-16.endive"
    # stripe-ruby 13 encodes arrays as repeated bare keys on v2 requests.
    # The Accounts API expects indexed include parameters instead.
    INCLUDES = %w[configuration.merchant requirements defaults identity].each_with_index.to_h do |field, index|
      [ "include[#{index}]", field ]
    end.freeze

    def initialize
      # Never fall back to the old shared credential for Connect.
      key = StripeAccounts.thinly_key if StripeAccounts.split?
      unless StripeAccounts.key_mode(key) == (Rails.env.production? ? "live" : "test") && key != StripeAccounts.levelcode_key
        raise Unavailable, "Creator payments are not configured for this environment."
      end

      @client = Stripe::StripeClient.new(key, stripe_version: API_VERSION)
    end

    def create(user)
      params = {
        contact_email: user.email, metadata: { user_id: user.id.to_s },
        dashboard: "full",
        defaults: { responsibilities: { fees_collector: "stripe", losses_collector: "stripe" } },
        # Let Stripe request capabilities after the creator selects a country.
        configuration: { merchant: {} }
      }
      data = request(:post, "/v2/core/accounts", params: params, opts: { idempotency_key: "thinly-support-account-v2-#{user.id}" })
      unless data[:object] == "v2.core.account" && data[:id].to_s.start_with?("acct_") && data[:applied_configurations]&.include?("merchant")
        raise Stripe::APIError, "Expected a connected merchant"
      end

      data[:id]
    end

    def onboarding_url(id)
      urls = {
        refresh_url: "#{SupportPayments.app_host}/earnings?connect=refresh",
        return_url: "#{SupportPayments.app_host}/earnings?connect=done"
      }
      params = { account: id, use_case: { type: "account_onboarding", account_onboarding: urls } }
      link = request(:post, "/v2/core/account_links", params: params)
      unless link[:object] == "v2.core.account_link" && link[:account] == id && link[:url].to_s.start_with?("https://")
        raise Stripe::APIError, "Invalid onboarding link"
      end

      link[:url]
    end

    def retrieve(id)
      data = request(:get, "/v2/core/accounts/#{CGI.escape(id)}", params: INCLUDES)
      raise Stripe::APIError, "Unexpected creator account" unless data[:object] == "v2.core.account" && data[:id] == id

      data
    end

    private

    def request(method, path, **options)
      data = @client.raw_request(method, path, **options).data
      raise Stripe::APIError, "Unexpected Stripe mode" unless data.is_a?(Hash) && data[:livemode] == Rails.env.production?

      data
    end
  end
end
