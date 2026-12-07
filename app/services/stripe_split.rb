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

  # Never copy an account onto itself.
  def accounts!
    source = account(source_opts)
    target = account(target_opts)
    raise Error, "Both keys belong to #{label(source)}: there is nothing to move between." if source.id == target.id

    [ source, target ]
  end

  def label(account)
    name = account.try(:settings)&.try(:dashboard)&.try(:display_name).presence ||
           account.try(:business_profile)&.try(:name).presence
    [ account.id, name && "(#{name})" ].compact.join(" ")
  end

  def mode(key)
    key.to_s.match?(/\A(sk|rk)_test_/) ? "test mode" : "live mode"
  end

  # The value of a field on a Stripe object or a plain hash, whichever it is.
  def read(object, key)
    RevenueLedger.read(object, key)
  end

  def apply?(value = ENV["APPLY"])
    StripeAccounts.truthy?(value)
  end
end
