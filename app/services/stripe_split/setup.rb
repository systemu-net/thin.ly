# frozen_string_literal: true

module StripeSplit
  # The smaller steps of the move: checking which account each key belongs to,
  # keeping each person's current customer as their LevelCode customer, and
  # creating thin.ly's webhook endpoints on its new account.
  module Setup
    module_function

    # Which Stripe account each key belongs to (never the keys themselves), and
    # whether the split can be turned on. Returns true when it can.
    def check(out: $stdout)
      thinly = StripeAccounts.thinly_key
      levelcode = StripeAccounts.levelcode_key
      thinly_account = Stripe::Account.retrieve(nil, { api_key: thinly }) if thinly
      levelcode_account = Stripe::Account.retrieve(nil, { api_key: levelcode }) if levelcode

      out.puts "Split:          #{StripeAccounts.split? ? "on" : "off"}"
      out.puts "Billing frozen: #{StripeAccounts.billing_frozen? ? "yes" : "no"}"
      out.puts "thin.ly key:    #{thinly_account ? "#{StripeSplit.label(thinly_account)}, #{StripeSplit.mode(thinly)}" : "not set"}"
      out.puts "LevelCode key:  #{levelcode_account ? "#{StripeSplit.label(levelcode_account)}, #{StripeSplit.mode(levelcode)}" : "not set"}"
      next_key = ENV["THINLY_NEXT_STRIPE_SECRET_KEY"].presence
      if next_key && !StripeAccounts.split?
        next_account = Stripe::Account.retrieve(nil, { api_key: next_key })
        out.puts "Next thin.ly:   #{StripeSplit.label(next_account)}, #{StripeSplit.mode(next_key)}"
      end

      separate = thinly_account && levelcode_account && thinly_account.id != levelcode_account.id
      if StripeAccounts.split?
        out.puts(separate ? "OK: thin.ly and LevelCode bill through separate accounts." : "PROBLEM: the split is on, but both keys reach the same account.")
      else
        out.puts "Before the split both products use one account; that is expected."
      end
      !StripeAccounts.split? || separate
    end

    # Each person's current customer becomes their LevelCode customer (LevelCode
    # keeps today's account). Only before the split: afterwards `stripe_id` is
    # thin.ly's and no longer LevelCode's.
    def keep_levelcode_customers(apply:, out: $stdout)
      raise Error, "Run this before turning STRIPE_SPLIT on." if StripeAccounts.split?

      scope = User.where(levelcode_stripe_id: nil).where.not(stripe_id: [ nil, "" ])
      count = scope.count
      scope.update_all("levelcode_stripe_id = stripe_id") if apply
      out.puts "#{apply ? "Kept" : "Would keep"} the current customer as the LevelCode customer for #{count} #{"person".pluralize(count)}."
      count
    end

    # thin.ly's two endpoints on its new account, pinned to the API version the
    # handlers parse (a new account defaults to a newer one). Each signing secret
    # is shown once, when its endpoint is created.
    def create_endpoints(apply:, base_url: ENV["WEBHOOK_BASE_URL"].presence || SalesMessages.app_origin, out: $stdout)
      _source, target_account = StripeSplit.accounts!
      out.puts "On #{StripeSplit.label(target_account)}:"
      existing = Stripe::WebhookEndpoint.list({ limit: 100 }, StripeSplit.target_opts).auto_paging_each.map(&:url)
      [
        [ "#{base_url}/api/v1/webhooks", PLAN_EVENTS, false, "STRIPE_WEBHOOK_SIGNING_SECRET" ],
        [ "#{base_url}/api/v1/webhooks/connect", CONNECT_EVENTS, true, "STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET" ]
      ].each do |url, events, connect, setting|
        next out.puts("  exists: #{url}") if existing.include?(url)
        next out.puts("  would create: #{url} (#{events.size} events#{connect ? ", connected accounts" : ""})") unless apply

        endpoint = Stripe::WebhookEndpoint.create(
          { url: url, enabled_events: events, connect: connect, api_version: Stripe.api_version || "2026-01-28.clover",
            metadata: { created_by: CREATED_BY } },
          StripeSplit.target_opts
        )
        out.puts "  created: #{url}"
        out.puts "    #{setting}=#{endpoint.secret}   (shown once; put it in the environment at the cutover)"
      end
    end
  end
end
