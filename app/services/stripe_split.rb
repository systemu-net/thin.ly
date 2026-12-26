# frozen_string_literal: true

# Moving thin.ly's billing off the Stripe account it shared with LevelCode
# Cloud (which LevelCode keeps) onto an account of its own.
# DEPLOY_CHECKLIST.md §J is the runbook, lib/tasks/thinly_stripe.rake runs the
# steps, and StripeAccounts is how the app picks an account day to day.
#
# Every step is a dry run unless asked to apply, reports what it did or would
# do, and is safe to run again.
module StripeSplit
  Error = Class.new(StandardError)

  # Where thin.ly's handlers listen on its own account
  # (Api::V1::WebhooksController#handle_event).
  PLAN_EVENTS = %w[
    checkout.session.completed
    checkout.session.async_payment_succeeded
    checkout.session.async_payment_failed
    invoice.paid
    invoice.payment_succeeded
    invoice.payment_failed
    invoice.payment_action_required
    customer.subscription.updated
    customer.subscription.deleted
    customer.subscription.trial_will_end
    customer.updated
  ].freeze

  # Events on creators' connected accounts (Api::V1::ConnectWebhooksController).
  CONNECT_EVENTS = %w[
    checkout.session.completed
    checkout.session.async_payment_succeeded
    checkout.session.async_payment_failed
    checkout.session.expired
    customer.subscription.created
    customer.subscription.updated
    customer.subscription.deleted
    invoice.paid
    invoice.payment_succeeded
    invoice.payment_failed
    invoice_payment.paid
    charge.refunded
    account.updated
  ].freeze

  # Stamped on everything the move creates, so a rerun can find it.
  COPIED_FROM = "copied_from"
  MIGRATED_FROM = "migrated_from"
  CREATED_BY = "thinly_stripe_split"
  # On a copy whose original is archived: it stays active until every
  # subscription has moved (Catalog.archive_after_move).
  ARCHIVE_AFTER_MOVE = "archive_after_move"

  module_function

  # Today's account, which LevelCode keeps: where thin.ly's billing moves from.
  def source_opts
    { api_key: StripeAccounts.levelcode_key }
  end

  # thin.ly's own account: where it moves to. Until the cutover the app still
  # bills through today's account, so the new key is read from
  # THINLY_NEXT_STRIPE_SECRET_KEY until STRIPE_SECRET_KEY takes it over.
  def target_opts
    key = StripeAccounts.split? ? StripeAccounts.thinly_key : ENV["THINLY_NEXT_STRIPE_SECRET_KEY"].presence
    raise Error, "Set THINLY_NEXT_STRIPE_SECRET_KEY to thin.ly's new account key first." if key.blank?

    { api_key: key }
  end

  def account(opts)
    Stripe::Account.retrieve(nil, opts)
  end

  # Check the keys before making any API calls. Stripe account IDs alone
  # cannot tell us whether we would be copying live data into test mode.
  def accounts!
    from = source_opts
    to = target_opts
    raise Error, "Both Stripe keys must use the same mode." unless mode(from[:api_key]) == mode(to[:api_key])

    source = account(from)
    target = account(to)
    raise Error, "Both keys belong to #{label(source)}: there is nothing to move between." if source.id == target.id
    if Rails.env.production? && !(target[:charges_enabled] && target[:payouts_enabled])
      raise Error, "Check the new thin.ly account: charges and payouts must both be enabled."
    end
    if !StripeAccounts.split? && StripeAccounts.thinly_key != from[:api_key]
      current = { api_key: StripeAccounts.thinly_key }
      unless mode(current[:api_key]) == mode(from[:api_key]) && account(current).id == source.id
        raise Error, "Before the split, thin.ly and LevelCode must use the same source account."
      end
    end

    [ source, target ]
  end

  def label(account)
    name = account.try(:settings)&.try(:dashboard)&.try(:display_name).presence ||
           account.try(:business_profile)&.try(:name).presence
    [ account.id, name && "(#{name})" ].compact.join(" ")
  end

  def mode(key)
    mode = StripeAccounts.key_mode(key)
    raise Error, "Missing or unrecognized Stripe secret key." unless mode
    raise Error, "The production split requires live Stripe keys." if Rails.env.production? && mode != "live"

    "#{mode} mode"
  end

  def require_freeze!
    raise Error, "Freeze thin.ly's billing first (THINLY_BILLING_FROZEN=true)." unless StripeAccounts.billing_frozen?
  end

  # The value of a field on a Stripe object or a plain hash, whichever it is.
  def read(object, key)
    RevenueLedger.read(object, key)
  end

  def apply?(value = ENV["APPLY"])
    case value
    when nil, "", "0" then false
    when "1" then true
    else raise Error, "Use APPLY=1 to write changes or omit APPLY for a dry run."
    end
  end
end
