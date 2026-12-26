# frozen_string_literal: true

module StripeSplit
  # The smaller steps of the move: checking which account each key belongs to,
  # keeping each person's current customer as their LevelCode customer, and
  # creating thin.ly's webhook endpoints on its new account.
  module Setup
    module_function

    # Check routing, not business approval. Never print credentials or raw
    # authentication errors (which can contain part of the supplied key).
    def check(out: $stdout, preflight: false)
      out.puts "Split:          #{StripeAccounts.split? ? "on" : "off"}"
      out.puts "Billing frozen: #{StripeAccounts.billing_frozen? ? "yes" : "no"}"
      out.puts "Creator payments: #{SupportPayments.enabled? ? "on" : "off"}"
      blocker = SupportPayments.launch_blocker
      out.puts "Production creator payments blocked: #{blocker}" if blocker

      source, target = StripeSplit.accounts!
      out.puts "LevelCode: #{StripeSplit.label(source)}, #{StripeSplit.mode(StripeSplit.source_opts[:api_key])}"
      out.puts "#{StripeAccounts.split? ? "thin.ly" : "Next thin.ly"}: #{StripeSplit.label(target)}, #{StripeSplit.mode(StripeSplit.target_opts[:api_key])}"
      if preflight
        StripeAccounts.verify!
        secret_error = SupportPayments.connect_secret_error
        raise Error, secret_error if StripeAccounts.split? && secret_error

        Catalog.verify_destination!
        out.puts "OK: thin.ly plan prices and billing portal."
        endpoints(out: out)
        out.puts "Confirm webhook scopes and signing secrets in Stripe. This does not verify business approval."
      end
      if StripeAccounts.split?
        out.puts "OK: thin.ly and LevelCode bill through separate accounts."
      else
        out.puts "OK: both products still use LevelCode's account. The staged thin.ly account is separate."
      end
      true
    rescue Error, StripeAccounts::ConfigurationError => e
      out.puts "STOP: #{e.message}"
      false
    rescue Stripe::StripeError => e
      out.puts "STOP: Stripe lookup failed (#{e.class}). Check API access and retry."
      false
    end

    # Each person's current customer becomes their LevelCode customer (LevelCode
    # keeps today's account). Only before the split: afterwards `stripe_id` is
    # thin.ly's and no longer LevelCode's.
    def keep_levelcode_customers(apply:, out: $stdout)
      raise Error, "Run this before turning STRIPE_SPLIT on." if StripeAccounts.split?
      StripeSplit.require_freeze! if apply

      scope = User.where(levelcode_stripe_id: nil).where.not(stripe_id: [ nil, "" ])
      count = scope.count
      scope.update_all("levelcode_stripe_id = stripe_id") if apply
      out.puts "#{apply ? "Kept" : "Would keep"} the current customer as the LevelCode customer for #{count} #{"person".pluralize(count)}."
      count
    end

    # Signing secrets go directly from Workbench to the secret store, never
    # through a task log. Validate an existing endpoint before reusing it.
    def create_endpoints(apply:, base_url: ENV["WEBHOOK_BASE_URL"].presence || SalesMessages.app_origin, out: $stdout)
      _source, target_account = StripeSplit.accounts!
      out.puts "On #{StripeSplit.label(target_account)}:"
      endpoints(base_url: base_url, out: out) do |url, events, connect, setting|
        next out.puts("  would create: #{url} (#{events.size} events#{connect ? ", connected accounts" : ""})") unless apply

        Stripe::WebhookEndpoint.create(
          { url: url, enabled_events: events, connect: connect, api_version: webhook_version,
            metadata: { created_by: CREATED_BY } },
          StripeSplit.target_opts
        )
        out.puts "  created: #{url}. Set #{setting} from Stripe Workbench at cutover."
      end
    end

    def webhook_version
      Stripe.api_version || "2026-01-28.clover"
    end

    def endpoints(base_url: ENV["WEBHOOK_BASE_URL"].presence || SalesMessages.app_origin, out: $stdout)
      base_url = base_url.chomp("/")
      raise Error, "Expected the production webhook origin https://thin.ly." if Rails.env.production? && base_url != "https://thin.ly"

      existing = Stripe::WebhookEndpoint.list({ limit: 100 }, StripeSplit.target_opts).auto_paging_each.group_by(&:url)
      [
        [ "#{base_url}/api/v1/webhooks", PLAN_EVENTS, false, "STRIPE_WEBHOOK_SIGNING_SECRET" ],
        [ "#{base_url}/api/v1/webhooks/connect", CONNECT_EVENTS, true, "STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET" ]
      ].each do |url, events, connect, setting|
        matches = existing.fetch(url, [])
        if matches.empty?
          raise Error, "Missing webhook: #{url}" unless block_given?

          next yield(url, events, connect, setting)
        end
        raise Error, "Duplicate endpoints for #{url}." unless matches.one?

        endpoint = matches.first
        raise Error, "Webhook disabled: #{url}" unless endpoint.status == "enabled"
        raise Error, "Expected API version #{webhook_version} on #{url}." unless endpoint.api_version == webhook_version

        missing = events - endpoint.enabled_events
        raise Error, "Missing events on #{url}: #{missing.join(", ")}" if missing.any?

        out.puts "  checked: #{url} (confirm #{connect ? "Connected accounts" : "Your account"} in Workbench)"
      end
    end
  end
end
