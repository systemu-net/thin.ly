# frozen_string_literal: true

module Levelcode
  # The person's customer in LevelCode's Stripe account (StripeAccounts).
  #
  # Before the split that is today's shared customer (users.stripe_id) unless
  # LevelCode already has its own. After it, LevelCode uses only its own
  # (users.levelcode_stripe_id): the backfill (thinly:stripe:split_customers)
  # gave everyone theirs, and anyone without one gets a new customer at their
  # first checkout.
  module StripeCustomer
    module_function

    def id_for(user)
      user.levelcode_stripe_id.presence || (StripeAccounts.split? ? nil : user.stripe_id.presence)
    end

    # A stored id is trusted, as it always was: LevelCode keeps the account those
    # customers live in. Only a missing one is made.
    def ensure!(user)
      existing = id_for(user)
      return existing if existing.present?

      user.with_lock do
        id_for(user).presence || create!(user)
      end
    end

    def create!(user)
      customer = Stripe::Customer.create(
        { email: user.email, metadata: { product: PRODUCT, user_id: user.id } },
        StripeAccounts.levelcode_opts
      )
      user.update_columns(levelcode_stripe_id: customer.id)
      Rails.logger.info("[Levelcode::StripeCustomer] New LevelCode customer for user #{user.id}")
      customer.id
    end
  end
end
