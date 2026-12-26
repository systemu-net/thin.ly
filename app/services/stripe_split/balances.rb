# frozen_string_literal: true

module StripeSplit
  # Moves customer balances (referral credits, mostly: Referrals.credit!) from
  # today's account to thin.ly's, as a matching pair of balance entries. Stripe's
  # customer copy doesn't carry balances.
  #
  # Only move a balance on the person's thin.ly customer. Leave ambiguous
  # shared balances for an operator. Both entries use stable retry keys.
  class Balances
    Outcome = Struct.new(:customer, :user_id, :cents, :status, :note, keyword_init: true)

    def initialize(card_map:, apply:, out: $stdout)
      @cards = card_map
      @apply = apply
      @out = out
    end

    def call
      raise Error, "Turn STRIPE_SPLIT on first." if @apply && !StripeAccounts.split?
      StripeSplit.require_freeze! if @apply

      StripeSplit.accounts!
      outcomes = []
      Stripe::Customer.list({ limit: 100 }, source).auto_paging_each do |customer|
        next if customer.try(:deleted) || customer.balance.to_i.zero?

        outcome = move(customer)
        outcomes << outcome
        @out.puts("  #{outcome.status.to_s.ljust(7)} #{customer.id} · user #{outcome.user_id || "—"} · " \
                  "#{format("$%.2f", outcome.cents / 100.0)} · #{outcome.note}")
      end
      outcomes
    end

    private

    def source = StripeSplit.source_opts
    def target = StripeSplit.target_opts

    def move(customer)
      cents = customer.balance.to_i
      user = User.find_by(stripe_id: customer.id)
      return outcome(customer, nil, cents, :skipped, "no matching thin.ly customer; decide by hand") unless user
      if User.where(levelcode_stripe_id: customer.id).where.not(id: user.id).exists? || User.where(stripe_id: customer.id).where.not(id: user.id).exists?
        return outcome(customer, user.id, cents, :skipped, "ambiguous customer ownership; decide by hand")
      end
      return outcome(customer, user.id, cents, :skipped, "also pays for LevelCode; decide by hand") if levelcode_paying?(user)

      new_customer = @cards.customer(customer.id)
      return outcome(customer, user.id, cents, :planned, "→ #{new_customer}") unless @apply

      currency = customer.try(:currency).presence || "usd"
      Stripe::Customer.create_balance_transaction(
        new_customer,
        { amount: cents, currency: currency, description: "Balance carried over when billing moved" },
        target.merge(idempotency_key: "thinly-balance-#{customer.id}-#{cents}")
      )
      Stripe::Customer.create_balance_transaction(
        customer.id,
        { amount: -cents, currency: currency, description: "Moved to thin.ly's own billing account" },
        source.merge(idempotency_key: "thinly-balance-source-#{customer.id}-#{cents}")
      )
      outcome(customer, user.id, cents, :moved, "→ #{new_customer}")
    rescue Stripe::StripeError => e
      outcome(customer, user&.id, cents, :error, "#{e.class}: #{e.message}")
    end

    def levelcode_paying?(user)
      user.credit_wallets.where(product: Levelcode::PRODUCT).where.not(plan_key: [ nil, Levelcode::FREE_PLAN_KEY ]).exists?
    end

    def outcome(customer, user_id, cents, status, note)
      Outcome.new(customer: customer.id, user_id: user_id, cents: cents, status: status, note: note)
    end
  end
end
