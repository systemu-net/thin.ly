# frozen_string_literal: true

module StripeSplit
  # Closing thin.ly's checkouts on today's account during the cutover, after
  # billing is frozen and before the split is turned on.
  #
  # A Checkout Session stays open for up to a day. One completed after the
  # split reports to LevelCode's handler, which ignores thin.ly's plans: the
  # customer would pay for a plan thin.ly never records, on an account it no
  # longer bills through, and the move would never see it. So thin.ly's open
  # sessions are expired (LevelCode's stay open: LevelCode keeps the account),
  # and every checkout completed in the last few days must have reached
  # /api/v1/webhooks, which claims each event in ProcessedStripeEvent, before
  # the split goes on.
  module Checkouts
    # Stripe retries a webhook for up to three days.
    LOOKBACK = 3.days
    COMPLETIONS = %w[checkout.session.completed checkout.session.async_payment_succeeded].freeze

    module_function

    # true when no thin.ly checkout is left open (or, in a dry run, none would
    # be) and no completed checkout is still on its way.
    def close(apply:, out: $stdout, now: Time.current)
      raise Error, "Run this before turning STRIPE_SPLIT on: after it, LevelCode's handler claims these events." if StripeAccounts.split?
      StripeSplit.require_freeze! if apply
      StripeSplit.accounts! if apply

      source = StripeSplit.source_opts
      open = Stripe::Checkout::Session.list({ status: "open", limit: 100 }, source).auto_paging_each.select do |session|
        thinly_session?(session, source)
      end
      open.each do |session|
        out.puts "  #{apply ? "expired" : "would expire"}: #{session.id} (#{session.customer || "no customer yet"})"
        Stripe::Checkout::Session.expire(session.id, {}, source) if apply
      end

      waiting = not_received(source, since: now - LOOKBACK)
      waiting.each { |event| out.puts "  not received yet: #{event.type} #{event.id} at #{Time.at(event.created).utc}" }

      out.puts "#{open.size} open thin.ly #{"checkout".pluralize(open.size)} #{apply ? "expired" : "to expire"}; " \
               "#{waiting.size} completed #{"checkout".pluralize(waiting.size)} not received yet"
      if waiting.any?
        out.puts "Wait for Stripe's retry, or resend those events from today's account (Developers → Events), then run this again."
      end
      (apply || open.empty?) && waiting.empty?
    end

    # Classify the whole batch before expiring anything. An unknown or mixed
    # checkout on the shared account needs an operator, not a guess.
    def thinly_session?(session, source)
      keys = Stripe::Checkout::Session.list_line_items(session.id, { limit: 100 }, source).auto_paging_each.map do |line|
        line.price.try(:lookup_key).to_s
      end
      return false if keys.any? && keys.all? { |key| Levelcode.plan(key) }
      return true if keys.one? && PlanCatalog::TIERS.include?(keys.first.delete_suffix("_year"))

      raise Error, "Cannot identify the owner of checkout #{session.id}; inspect it before proceeding."
    end

    # Completions that haven't reached thin.ly's endpoint: no claim yet, and
    # Stripe still trying to deliver them (or, for a completed checkout, given
    # up on: its endpoint always listens for those).
    def not_received(source, since:)
      Stripe::Event.list({ types: COMPLETIONS, created: { gte: since.to_i }, limit: 100 }, source).auto_paging_each.select do |event|
        next false if ProcessedStripeEvent.exists?(stripe_event_id: event.id)

        event.type == "checkout.session.completed" || event.try(:pending_webhooks).to_i.positive?
      end
    end
  end
end
