# frozen_string_literal: true

# Which Stripe account each product bills through.
#
# thin.ly and LevelCode Cloud shared one Stripe account until the split
# (DEPLOY_CHECKLIST.md §J). LevelCode keeps that account; thin.ly moves to a
# new one of its own.
#
# Until STRIPE_SPLIT is on, nothing changes: both products resolve to the one
# key and the one webhook secret the app has always used. The cutover turns it
# on together with thin.ly's new key and secret. From then on thin.ly's calls go
# to its own account (the global Stripe.api_key), and every LevelCode call
# passes LevelCode's key per request (`levelcode_opts`).
module StripeAccounts
  # The split is on but its settings can't be right. The app refuses to boot
  # rather than send one product's charges through the other's account.
  ConfigurationError = Class.new(StandardError)

  FROZEN_MESSAGE = "Billing is being updated. Please try again in a few minutes."

  module_function

  def split?
    flag?("STRIPE_SPLIT")
  end

  def key_mode(key)
    key.to_s[/\A(?:sk|rk)_(live|test)_\S+\z/, 1]
  end

  # thin.ly's key, which is also the global Stripe.api_key: thin.ly makes most
  # of the calls. After the split it must come from the environment, because
  # the key in the credentials is LevelCode's account.
  def thinly_key
    env("STRIPE_SECRET_KEY") || (split? ? nil : credential(:stripe_secret_key))
  end

  # LevelCode's key. Before the split it is simply today's key.
  def levelcode_key
    env("LEVELCODE_STRIPE_SECRET_KEY") || (split? ? credential(:stripe_secret_key) : thinly_key)
  end

  def thinly_webhook_secret
    env("STRIPE_WEBHOOK_SIGNING_SECRET") || (split? ? nil : credential(:stripe_webhook_signing_secret))
  end

  def levelcode_webhook_secret
    env("LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET") ||
      (split? ? credential(:stripe_webhook_signing_secret) : thinly_webhook_secret)
  end

  # Per-request options for every LevelCode Stripe call. With no key at all
  # (a spec, or CI without credentials) the call falls back to the global key,
  # as it always did: Stripe's library refuses a per-request key of nil.
  def levelcode_opts
    key = levelcode_key
    key.present? ? { api_key: key } : {}
  end

  # The cutover's freeze: thin.ly's checkout, plan changes, cancel offers and
  # billing portal wait while subscriptions move between accounts.
  def billing_frozen?
    flag?("THINLY_BILLING_FROZEN")
  end

  # The boot check (config/initializers/stripe.rb). It compares settings and
  # never calls Stripe; `bin/rails thinly:stripe:check` is what asks Stripe
  # which account each key belongs to.
  def verify!
    return unless split?

    missing = []
    missing << "STRIPE_SECRET_KEY" if thinly_key.blank?
    missing << "STRIPE_WEBHOOK_SIGNING_SECRET" if thinly_webhook_secret.blank?
    missing << "LevelCode's Stripe key" if levelcode_key.blank?
    missing << "LevelCode's webhook secret" if levelcode_webhook_secret.blank?
    if missing.any?
      raise ConfigurationError, "STRIPE_SPLIT is on, but #{missing.to_sentence} #{missing.one? ? "is" : "are"} not set."
    end
    raise ConfigurationError, "STRIPE_SPLIT is on, but thin.ly and LevelCode use the same Stripe key." if thinly_key == levelcode_key
    if thinly_webhook_secret == levelcode_webhook_secret
      raise ConfigurationError, "STRIPE_SPLIT is on, but thin.ly and LevelCode use the same webhook secret."
    end
    if Rails.env.production? && [ thinly_key, levelcode_key ].any? { |key| key_mode(key) != "live" }
      raise ConfigurationError, "The production split requires two live Stripe keys."
    end
  end

  # thin.ly's customer for `user`, in thin.ly's account, made on first need.
  #
  # Before the split a stored id is trusted, as it always was, and only a
  # missing one is made (a LevelCode signup has no thin.ly customer). After it,
  # a stored id can name a customer that exists only in LevelCode's account:
  # someone who signed up after Stripe's customer copy, or whom the copy left
  # out. That customer stays theirs at LevelCode, and thin.ly makes a new one.
  # Returns nil for a fan, who buys nothing.
  def ensure_thinly_customer!(user)
    return nil if user.fan?
    return user.stripe_id if user.stripe_id.present? && !split?

    user.with_lock do
      if user.stripe_id.present? && (!split? || thinly_customer?(user.stripe_id))
        user.stripe_id
      else
        replace_thinly_customer!(user)
      end
    end
  end

  def replace_thinly_customer!(user)
    previous = user.stripe_id
    customer = Stripe::Customer.create(email: user.email)
    changes = { stripe_id: customer.id }
    # Before the split, any customer was made in today's account, which stays LevelCode's.
    changes[:levelcode_stripe_id] = previous if previous.present? && user.levelcode_stripe_id.blank?
    user.update_columns(changes)
    user.subscriptions.where(product: RevenueLedger::PRODUCT).update_all(customer_id: customer.id)
    Rails.logger.info("[StripeAccounts] New thin.ly customer for user #{user.id} (was #{previous.presence || "none"})")
    customer.id
  end

  # Does the customer exist, undeleted, in thin.ly's account? A retrieve
  # returns deleted customers rather than raising, so both cases count.
  def thinly_customer?(customer_id)
    !Stripe::Customer.retrieve(customer_id).try(:deleted)
  rescue Stripe::InvalidRequestError => e
    raise unless e.http_status == 404 || e.code == "resource_missing"

    false
  end

  def env(name)
    ENV[name].presence
  end

  def credential(name)
    Rails.application.credentials.dig(name).presence
  end

  def flag?(name)
    case ENV[name].to_s.strip.downcase
    when "true", "1", "on" then true
    when "", "false", "0", "off" then false
    else raise ConfigurationError, "Set #{name} to true or false."
    end
  end
end
