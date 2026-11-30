# frozen_string_literal: true

module StripeSplit
  # Test mode only. Stripe's customer copy doesn't exist between test-mode
  # accounts, so a rehearsal stands in for it: for each customer behind a thin.ly
  # subscription in today's (test) account, it makes a customer with a test card
  # on thin.ly's (test) account and writes the same kind of mapping file the real
  # copy gives. The new customers get new ids, which the move handles the same way.
  module Rehearsal
    HEADERS = %w[customer_id_old customer_id_new payment_method_id_old payment_method_id_new].freeze

    module_function

    def copy_customers(path:, out: $stdout)
      keys = [ StripeSplit.source_opts[:api_key], StripeSplit.target_opts[:api_key] ]
      raise Error, "Rehearsals run in test mode only." unless keys.all? { |key| StripeSplit.mode(key) == "test mode" }

      StripeSplit.accounts!
      customers = cards_by_customer
      File.open(path, "w") do |file|
        file.puts HEADERS.join(",")
        customers.each do |old_customer, old_cards|
          new_customer, new_card = copy(old_customer)
          (old_cards.presence || [ nil ]).each { |old_card| file.puts [ old_customer.id, new_customer, old_card, new_card ].join(",") }
        end
      end
      out.puts "Copied #{customers.size} test #{"customer".pluralize(customers.size)}; mapping file: #{path}"
      customers.size
    end

    # Each customer behind a thin.ly subscription, with every card those
    # subscriptions could charge: their own, or the customer's default.
    def cards_by_customer
      found = {}
      Subscription.where(product: RevenueLedger::PRODUCT).where.not(subscription_id: [ nil, "" ]).find_each do |row|
        old = Stripe::Subscription.retrieve(row.subscription_id, StripeSplit.source_opts)
        customer = Stripe::Customer.retrieve(old.customer, StripeSplit.source_opts)
        entry = (found[customer.id] ||= [ customer, Set.new ])
        [ old.try(:default_payment_method), customer.try(:invoice_settings).try(:default_payment_method) ].each do |card|
          card = card.try(:id) || card
          entry.last << card if card.present?
        end
      rescue Stripe::InvalidRequestError
        next
      end
      found.values.map { |customer, cards| [ customer, cards.to_a ] }
    end

    def copy(old_customer)
      target = StripeSplit.target_opts
      created = Stripe::Customer.create(
        { email: old_customer.email, payment_method: "pm_card_visa", metadata: { StripeSplit::COPIED_FROM => old_customer.id } },
        target
      )
      card = Stripe::PaymentMethod.list({ customer: created.id, type: "card", limit: 1 }, target).data.first
      Stripe::Customer.update(created.id, { invoice_settings: { default_payment_method: card.id } }, target)
      [ created.id, card.id ]
    end
  end
end
