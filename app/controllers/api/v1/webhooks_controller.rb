class Api::V1::WebhooksController < ApplicationController
  skip_before_action :verify_authenticity_token, only: [ :create ]

  # POST /api/v1/webhooks — receive webhook events from Stripe
  def create
    payload = request.body.read
    signature_header = request.env["HTTP_STRIPE_SIGNATURE"]

    begin
      event, @stripe_account = verify_event(payload, signature_header)
    rescue JSON::ParserError => e
      Rails.logger.error("[Stripe Webhook] JSON Parse Error: #{e.message}")
      return render json: { error: "Invalid payload" }, status: 400
    rescue Stripe::SignatureVerificationError => e
      Rails.logger.error("[Stripe Webhook] Signature Verification Failed: #{e.message}")
      return render json: { error: "Invalid signature" }, status: 400
    end

    Rails.logger.info("[Stripe Webhook] Received: #{event.type} (#{event.id})")

    # After the split, LevelCode's account keeps posting here until its endpoint
    # moves to /api/levelcode/v1/stripe_webhooks. Those events are LevelCode's
    # alone: thin.ly's handlers must never act on them.
    if @stripe_account == :levelcode
      return head(::Levelcode::StripeEvents.process(event) == :retry ? :internal_server_error : :ok)
    end

    # The hard guard (CREATOR_PAGES.md §10): an event from a creator's connected
    # account carries `account`, and is never a thin.ly plan event. A member's
    # subscription must never be read as a plan. Answer before claiming the
    # event id: both endpoints share ProcessedStripeEvent, and a claim here
    # would make the Connect endpoint skip it.
    if event.respond_to?(:account) && event.account.present?
      Rails.logger.warn("[Stripe Webhook] Ignored a connected-account event: #{event.type} (#{event.id}) from #{event.account}")
      return head :ok
    end

    begin
      # Claim idempotency up-front so that only one process handles a given Stripe event.
      ProcessedStripeEvent.mark_as_processed!(event.id, event.type)
    rescue ActiveRecord::RecordNotUnique
      Rails.logger.info("[Stripe Webhook] Skipping duplicate: #{event.id}")
      return head :ok
    end

    handle_event(event)
    head :ok
  rescue Levelcode::WebhookSync::SyncError => e
    # The money-critical wallet sync failed AFTER we claimed idempotency — release the claim so Stripe's
    # retry re-runs it (a non-2xx triggers the retry; bounded by Stripe's ~3-day retry window). Without
    # this, a stranded teardown would leave a canceled wallet fully funded.
    ProcessedStripeEvent.where(stripe_event_id: event&.id).delete_all
    Rails.logger.error("[Stripe Webhook] Wallet sync failed; released idempotency for retry: #{event&.id} (#{e.message})")
    head :internal_server_error
  rescue => e
    Rails.logger.error("[Stripe Webhook] Unhandled error processing #{event&.type}: #{e.message}")
    Rails.logger.error(e.backtrace&.first(10)&.join("\n"))
    head :ok # Always return 200 so Stripe doesn't retry indefinitely
  end

  private

  # ─── Event Router ───────────────────────────────────────────────

  def handle_event(event)
    obj = event.data.object

    # LevelCode Cloud (Levelcode): provision/reset the CreditWallet from subscription
    # events. Self-filters to product 'levelcode' by Stripe price lookup_key and
    # no-ops for link-shortener subscriptions, so it is safe to call for every
    # event (SPEC §3.7 / DECISIONS D11). Never let it break the primary webhook.
    # Only while the two products share one account: after the split, thin.ly's
    # account carries no LevelCode plans, and LevelCode's events arrive signed
    # with LevelCode's secret (see #verify_event).
    if @stripe_account == :shared
      begin
        Levelcode::WebhookSync.call(event)
      rescue StandardError => e
        Rails.logger.error("[Stripe Webhook] Levelcode::WebhookSync failed: #{e.message}")
        # Money-critical: re-raise so create() releases idempotency and Stripe retries, rather than
        # silently stranding a teardown/provision. (WebhookSync swallows its own Stripe API errors, so
        # what reaches here is a durable failure — DB/etc. — worth retrying.)
        raise Levelcode::WebhookSync::SyncError, e.message
      end
    end

    case event.type

    # ── Checkout Session Events ──────────────────────────────────
    when "checkout.session.completed"
      Rails.logger.info("[Stripe Webhook] Checkout completed: #{obj.id}, customer: #{obj.customer}")
      # For subscription checkouts, sync the subscription immediately.
      # This is the primary fulfillment point — invoice.paid may not fire
      # reliably across all Stripe API versions and webhook configurations.
      fulfill_checkout_subscription(obj) if obj.mode == "subscription"

    when "checkout.session.async_payment_succeeded"
      # Delayed payment method (e.g. bank debit) confirmed after checkout.
      Rails.logger.info("[Stripe Webhook] Async payment succeeded: #{obj.id}, customer: #{obj.customer}")
      fulfill_checkout_subscription(obj) if obj.mode == "subscription"

    when "checkout.session.async_payment_failed"
      # Delayed payment method failed after checkout.
      handle_payment_failed(obj.customer, subscription_id: obj.subscription)

    # ── Invoice Events ───────────────────────────────────────────
    when "invoice.paid"
      # The single source of truth for all successful subscription payments.
      # Fires for initial purchase, renewals, and out-of-band payments.
      handle_invoice_paid(obj)

    when "invoice.payment_succeeded"
      # Essentially the same as invoice.paid (minus out-of-band payments).
      # Handle it identically so it works regardless of which event is
      # enabled on the Stripe webhook endpoint.
      handle_invoice_paid(obj)

    when "invoice.payment_failed"
      # A payment attempt on an invoice failed — start (or continue) recovery.
      handle_invoice_payment_failed(obj)

    when "invoice.payment_action_required"
      # Customer needs to complete an action (e.g. 3D Secure authentication).
      handle_payment_action_required(obj)

    # ── Subscription Events ──────────────────────────────────────
    when "customer.subscription.updated"
      # Plan change, status change, or trial update.
      handle_subscription_updated(obj)

    when "customer.subscription.deleted"
      # Subscription was canceled or expired.
      handle_subscription_deleted(obj)

    when "customer.subscription.trial_will_end"
      # Trial ends in ~3 days. Send a heads-up email.
      handle_trial_will_end(obj)

    # ── Customer Events ──────────────────────────────────────────
    when "customer.updated"
      # A new default card saved in the billing portal: put it on a failing
      # subscription too and retry the open invoice.
      handle_customer_updated(obj)

    else
      Rails.logger.warn("[Stripe Webhook] Unhandled event type: #{event.type}")
    end
  end

  # ─── Checkout Fulfillment ────────────────────────────────────

  def fulfill_checkout_subscription(session)
    subscription_id = session.subscription
    unless subscription_id.present?
      Rails.logger.warn("[Stripe Webhook] Checkout session #{session.id} has no subscription ID")
      return
    end

    user = find_user_by_stripe_id(session.customer)
    return unless user

    stripe_subscription = Stripe::Subscription.retrieve(subscription_id)
    return if skip_levelcode?(stripe_subscription, "checkout #{session.id}")

    subscription = Subscription.find_by(subscription_id: stripe_subscription.id) ||
                   Subscription.find_by(customer_id: user.stripe_id)

    unless subscription
      Rails.logger.error("[Stripe Webhook] Subscription not found for customer: #{user.stripe_id}")
      return
    end

    sync_subscription(subscription, stripe_subscription)

    # Send the welcome / payment-confirmed email with invoice details.
    # The latest_invoice on the subscription points to the checkout invoice.
    send_checkout_confirmation_email(user, stripe_subscription)

    Rails.logger.info("[Stripe Webhook] Subscription synced from checkout for #{user.email} (sub: #{subscription_id})")
  end

  # ─── Invoice Handlers ──────────────────────────────────────────

  def handle_invoice_paid(invoice)
    subscription_id = invoice_subscription_id(invoice)

    unless subscription_id.present?
      Rails.logger.info("[Stripe Webhook] invoice.paid is not subscription-related, skipping")
      return
    end

    user = find_user_by_stripe_id(invoice.customer)
    return unless user

    stripe_subscription = Stripe::Subscription.retrieve(subscription_id)
    return if skip_levelcode?(stripe_subscription, "invoice #{invoice.id}")

    subscription = Subscription.find_by(customer_id: user.stripe_id)
    unless subscription
      Rails.logger.error("[Stripe Webhook] Subscription not found for customer: #{user.stripe_id}")
      return
    end

    sync_subscription(subscription, stripe_subscription)
    record_recovery(subscription, via: "invoice_paid")

    invoice_data = extract_invoice_data(invoice, stripe_subscription)

    # Send the right email: first payment vs recurring renewal.
    # Skip the first-payment email here because checkout.session.completed
    # already sends it via send_checkout_confirmation_email. This avoids
    # duplicate welcome emails when both events fire (the normal case).
    if invoice.billing_reason == "subscription_create"
      Rails.logger.info("[Stripe Webhook] Skipping email for subscription_create — handled by checkout fulfillment")
    else
      SubscriptionMailer.with(user: user, invoice_data: invoice_data).payment_successful.deliver_later
    end

    Rails.logger.info("[Stripe Webhook] invoice.paid processed for #{user.email} (reason: #{invoice.billing_reason})")
  end

  def handle_payment_action_required(invoice)
    return if skip_levelcode_id?(invoice_subscription_id(invoice), "payment_action_required #{invoice.id}")

    user = find_user_by_stripe_id(invoice.customer)
    return unless user

    # The hosted_invoice_url lets the customer complete authentication
    Rails.logger.warn(
      "[Stripe Webhook] Payment action required for #{user.email}. " \
      "Invoice: #{invoice.id}, URL: #{invoice.hosted_invoice_url}"
    )

    SubscriptionMailer.with(user: user, url: invoice.hosted_invoice_url).payment_action_required.deliver_later
  end

  # ─── Subscription Handlers ─────────────────────────────────────

  def handle_subscription_updated(stripe_subscription)
    return if skip_levelcode?(stripe_subscription, "subscription.updated #{stripe_subscription.id}")

    user = find_user_by_stripe_id(stripe_subscription.customer)
    return unless user

    subscription = Subscription.find_by(subscription_id: stripe_subscription.id) ||
                   Subscription.find_by(customer_id: user.stripe_id)

    unless subscription
      Rails.logger.error(
        "[Stripe Webhook] Subscription not found for subscription: #{stripe_subscription.id}, " \
        "customer: #{user.stripe_id}"
      )
      return
    end

    # Track cancel_at_period_end changes (set via Stripe billing portal or API)
    was_canceling = subscription.cancel_at_period_end?
    is_canceling = stripe_subscription.cancel_at_period_end

    sync_subscription(subscription, stripe_subscription)
    record_recovery(subscription, via: "subscription_active") if subscription.status == "active"

    # Notify user when cancellation is scheduled or reactivated
    if !was_canceling && is_canceling
      Rails.logger.info("[Stripe Webhook] Subscription scheduled to cancel at period end for #{user.email}")
      SubscriptionMailer.with(user: user, period_end: subscription.current_period_end).cancellation_scheduled.deliver_later
    elsif was_canceling && !is_canceling
      Rails.logger.info("[Stripe Webhook] Subscription reactivated for #{user.email}")
      SubscriptionMailer.with(user: user).subscription_reactivated.deliver_later
    end

    Rails.logger.info(
      "[Stripe Webhook] Subscription updated for #{user.email}: " \
      "status=#{stripe_subscription.status}, cancel_at_period_end=#{is_canceling}, id=#{stripe_subscription.id}"
    )
  end

  def handle_subscription_deleted(stripe_subscription)
    return if skip_levelcode?(stripe_subscription, "subscription.deleted #{stripe_subscription.id}")

    user = find_user_by_stripe_id(stripe_subscription.customer)
    return unless user

    subscription = user.subscriptions.find_by(subscription_id: stripe_subscription.id)
    unless subscription
      Rails.logger.error("[Stripe Webhook] Subscription to cancel not found: #{stripe_subscription.id}")
      return
    end

    previous_status = subscription.status
    previous_plan = subscription.plan&.name
    subscription.update(
      status: "canceled",
      subscription_id: nil,
      stripe_price_id: nil,
      cancel_at_period_end: false
    )
    subscription.plan.update(Plan::DEFAULT_PLAN)
    record_revenue(subscription, 0, previous_status, plan: previous_plan, details: stripe_subscription)
    PaymentRecovery.stopped!(subscription)

    SubscriptionMailer.with(user: user).subscription_canceled.deliver_later
    Rails.logger.info("[Stripe Webhook] Subscription canceled for #{user.email}")
  end

  def handle_trial_will_end(stripe_subscription)
    return if skip_levelcode?(stripe_subscription, "trial_will_end #{stripe_subscription.id}")

    user = find_user_by_stripe_id(stripe_subscription.customer)
    return unless user

    trial_end = Time.at(stripe_subscription.trial_end).to_datetime
    Rails.logger.info("[Stripe Webhook] Trial ending on #{trial_end} for #{user.email}")

    # TODO: send a trial-ending-soon email
    # SubscriptionMailer.with(user: user, trial_end: trial_end).trial_will_end.deliver_now
  end

  # ─── Failed-payment recovery ────────────────────────────────────

  # A renewal failed. The first failure sends the first notice; Stripe's later
  # retries only update what is owed and when it retries next (the day-3 and
  # day-7 notes come from PaymentRecoveryReminderJob), so a customer is not
  # sent a new alarm with every automatic retry.
  def handle_invoice_payment_failed(invoice)
    subscription_id = invoice_subscription_id(invoice)
    return if skip_levelcode_id?(subscription_id, "payment_failed")

    user = find_user_by_stripe_id(invoice.customer)
    return unless user

    subscription = (subscription_id.present? && user.subscriptions.find_by(subscription_id: subscription_id)) ||
                   user.thinly_subscription
    unless subscription
      SubscriptionMailer.with(user: user).payment_failed.deliver_later
      return
    end

    if PaymentRecovery.failed!(subscription, invoice)
      PaymentRecoveryMailer.with(subscription: subscription).first_notice.deliver_later
      Rails.logger.info("[Stripe Webhook] First failed-payment notice queued for #{user.email}")
    end
  end

  def record_recovery(subscription, via:)
    PaymentRecovery.recovered!(subscription, via: via)
  rescue StandardError => e
    Rails.logger.error("[Stripe Webhook] Payment recovery not recorded for subscription #{subscription&.id}: #{e.class}: #{e.message}")
  end

  def handle_customer_updated(customer)
    user = User.find_by(stripe_id: RevenueLedger.read(customer, :id))
    subscription = user&.thinly_subscription
    return unless subscription&.past_due_since

    payment_method = RevenueLedger.read(RevenueLedger.read(customer, :invoice_settings), :default_payment_method)
    payment_method = RevenueLedger.read(payment_method, :id) || payment_method unless payment_method.is_a?(String)
    result = PaymentRecovery.sync_card!(subscription, payment_method)
    Rails.logger.info("[Stripe Webhook] New card for failing subscription #{subscription.id}: #{result.inspect}") if result
  end

  # ─── Shared Helpers ─────────────────────────────────────────────

  def handle_payment_failed(customer_id, subscription_id: nil)
    return if skip_levelcode_id?(subscription_id, "payment_failed")

    user = find_user_by_stripe_id(customer_id)
    return unless user

    SubscriptionMailer.with(user: user).payment_failed.deliver_later
    Rails.logger.info("[Stripe Webhook] Payment failed email sent to #{user.email}")
  end

  # Retrieve the checkout invoice from the subscription and send
  # the welcome / payment-confirmed email with invoice PDF attached.
  def send_checkout_confirmation_email(user, stripe_subscription)
    invoice_id = stripe_subscription.respond_to?(:latest_invoice) ? stripe_subscription.latest_invoice : nil

    invoice_data = {}
    if invoice_id.present?
      begin
        invoice = Stripe::Invoice.retrieve(invoice_id)
        invoice_data = extract_invoice_data(invoice, stripe_subscription)
      rescue Stripe::StripeError => e
        Rails.logger.warn("[Stripe Webhook] Could not retrieve invoice #{invoice_id}: #{e.message}")
      end
    end

    SubscriptionMailer.with(user: user, invoice_data: invoice_data).payment_completed.deliver_later
    Rails.logger.info("[Stripe Webhook] Welcome email queued for #{user.email}")
  rescue StandardError => e
    # Never let an email failure prevent subscription fulfillment
    Rails.logger.error("[Stripe Webhook] Failed to send checkout confirmation email: #{e.message}")
  end

  def find_user_by_stripe_id(stripe_customer_id)
    user = User.find_by(stripe_id: stripe_customer_id)
    if user.nil? && User.exists?(levelcode_stripe_id: stripe_customer_id)
      # A LevelCode-only customer: its events still pass here while the two
      # products share one account, and LevelCode's sync has them.
      Rails.logger.info("[Stripe Webhook] Customer #{stripe_customer_id} is LevelCode's, not thin.ly's")
    elsif user.nil?
      Rails.logger.error("[Stripe Webhook] User not found for stripe customer: #{stripe_customer_id}")
    end
    user
  end

  # Which account signed the event. Before the split there is one secret, and
  # the event is shared: LevelCode's wallet sync and thin.ly's handlers both
  # see it, as they always have. After it, thin.ly's secret means a thin.ly
  # event, and LevelCode's secret means one of LevelCode's.
  def verify_event(payload, signature_header)
    unless StripeAccounts.split?
      return [ Stripe::Webhook.construct_event(payload, signature_header, StripeAccounts.thinly_webhook_secret), :shared ]
    end

    begin
      [ Stripe::Webhook.construct_event(payload, signature_header, StripeAccounts.thinly_webhook_secret), :thinly ]
    rescue Stripe::SignatureVerificationError
      [ Stripe::Webhook.construct_event(payload, signature_header, StripeAccounts.levelcode_webhook_secret), :levelcode ]
    end
  end

  # ─── Product-key routing ────────────────────────────────────────
  #
  # One Stripe account can host BOTH products (the link shortener AND LevelCode Cloud).
  # Levelcode::WebhookSync runs first on every event and owns LevelCode subscriptions
  # (it provisions the CreditWallet). The shortener handlers below MUST skip those — a
  # LevelCode price carries a Levelcode::PLANS lookup_key, whereas shortener prices don't.
  # Without this guard a LevelCode purchase's checkout/invoice/subscription events resolve
  # to the user's link-shortener Subscription row and, because LevelCode products carry no
  # links/qr_codes metadata, sync_subscription would zero the shortener Plan
  # (metadata["links"].to_i => 0). Mirror image of Levelcode::WebhookSync#levelcode_plan?.
  def levelcode_subscription?(stripe_subscription)
    lookup_key = stripe_subscription&.items&.data&.first&.price&.lookup_key
    lookup_key.present? && Levelcode.plan(lookup_key).present?
  end

  # `return if skip_levelcode?(sub, context)` — logs and short-circuits a shortener handler
  # when the event actually belongs to LevelCode Cloud (owned by Levelcode::WebhookSync).
  def skip_levelcode?(stripe_subscription, context)
    return false unless levelcode_subscription?(stripe_subscription)

    Rails.logger.info("[Stripe Webhook] #{context}: LevelCode Cloud subscription — owned by Levelcode::WebhookSync, skipping shortener sync")
    true
  end

  # Same guard for handlers that only hold a subscription id (the payment-failure / action-required
  # paths). Retrieves the subscription to read its lookup_key. Fails OPEN to the shortener path on a
  # missing id or any Stripe error — a possibly-misbranded dunning email beats dropping the notice.
  def skip_levelcode_id?(subscription_id, context)
    return false if subscription_id.blank?

    skip_levelcode?(Stripe::Subscription.retrieve(subscription_id), context)
  rescue Stripe::StripeError => e
    Rails.logger.warn("[Stripe Webhook] #{context}: could not resolve product for #{subscription_id} (#{e.message}); treating as shortener")
    false
  end

  # The subscription id on an invoice. Stripe API 2024-12-18 moved it to
  # parent.subscription_details.subscription; older/replayed events still carry invoice.subscription.
  def invoice_subscription_id(invoice)
    id = invoice.parent&.subscription_details&.subscription
    id = invoice.try(:subscription) if id.blank?
    id
  end

  def sync_subscription(subscription, stripe_subscription)
    item = stripe_subscription.items.data[0]
    stripe_plan = item.plan
    previous_status = subscription.status

    # Fetch product metadata before opening the transaction so that a Stripe API
    # failure here does not roll back the subscription sync that follows.
    stripe_product = stripe_plan.product
    metadata = nil
    begin
      metadata = Stripe::Product.retrieve(stripe_product).metadata.as_json
    rescue Stripe::StripeError => e
      Rails.logger.error("[Stripe Webhook] Could not retrieve product #{stripe_product}: #{e.message}")
    end

    ActiveRecord::Base.transaction do
      # Always sync subscription-level data regardless of product metadata
      subscription.update!(
        current_period_start: Time.at(item.current_period_start).to_datetime,
        current_period_end: Time.at(item.current_period_end).to_datetime,
        interval: stripe_plan.interval,
        status: stripe_subscription.status,
        subscription_id: stripe_subscription.id,
        stripe_price_id: item.price&.id,
        cancel_at_period_end: stripe_subscription.cancel_at_period_end || false
      )

      # Sync plan limits from Stripe product metadata
      if metadata.present?
        subscription.plan.update!(
          name: metadata["name"],
          links: metadata["links"].to_i,
          qr_codes: metadata["qr_codes"].to_i,
          brand_pages: metadata["brand_pages"].to_i,
          campaigns: metadata["campaigns"].to_i
        )
      elsif metadata
        # nil means the API call failed (already logged); empty hash means no metadata on the product
        Rails.logger.error("[Stripe Webhook] No metadata on product: #{stripe_product}")
      end
    end

    # Billing paused instead of a cancellation: no revenue until it resumes,
    # which Stripe does on its own at `resumes_at`.
    pause = RevenueLedger.read(stripe_subscription, :pause_collection)
    resumes_at = RevenueLedger.read(pause, :resumes_at)
    subscription.update_columns(paused_until: pause.present? && resumes_at ? Time.at(resumes_at) : nil)

    monthly = RevenueLedger.stripe_item_monthly_cents(item) ||
              PlanCatalog.monthly_cents(subscription.plan&.name, subscription.interval)
    record_revenue(subscription, monthly, previous_status, plan: subscription.plan&.name, paused: pause.present?)
  end

  # What the customer pays now, into the revenue ledger the sales cockpit reads.
  # Bookkeeping must never fail a webhook that already synced the subscription,
  # so an error here is logged and swallowed.
  def record_revenue(subscription, monthly_cents, previous_status, plan:, details: nil, paused: false)
    cancellation = RevenueLedger.read(details, :cancellation_details)
    event = RevenueLedger.apply!(
      subscription,
      mrr_cents: monthly_cents,
      status: subscription.status,
      previous_status: previous_status,
      paused: paused,
      properties: {
        plan: plan,
        interval: subscription.interval,
        cancellation_reason: RevenueLedger.read(cancellation, :reason),
        feedback: RevenueLedger.read(cancellation, :feedback),
        comment: RevenueLedger.read(cancellation, :comment).to_s.first(500).presence
      }.compact
    )
    # A first payment may finish a referral: credit the friend who brought them.
    Referrals.on_first_payment!(event)
  rescue StandardError => e
    Rails.logger.error("[Stripe Webhook] Revenue ledger not updated for subscription #{subscription&.id}: #{e.class}: #{e.message}")
  end

  # Build a hash of invoice details for email templates and PDF attachment.
  # Gracefully handles missing fields so the email still sends even if
  # some data is unavailable.
  def extract_invoice_data(invoice, stripe_subscription)
    item = stripe_subscription.items.data[0]
    amount_cents = invoice.respond_to?(:amount_paid) ? invoice.amount_paid : nil
    currency = invoice.respond_to?(:currency) ? invoice.currency&.upcase : "USD"

    # Plan name: try nickname first, then fall back to the Stripe product name
    plan_name = item&.plan&.nickname || item&.price&.nickname
    if plan_name.blank? && item&.price&.product.present?
      begin
        product = Stripe::Product.retrieve(item.price.product)
        plan_name = product.name
      rescue Stripe::StripeError => e
        Rails.logger.warn("[Stripe Webhook] Could not retrieve product name: #{e.message}")
      end
    end

    # Card last4: try charge first, fall back to payment_intent's latest_charge
    card_last4 = nil
    begin
      if invoice.respond_to?(:charge) && invoice.charge.present?
        charge = Stripe::Charge.retrieve(invoice.charge)
        card_last4 = charge.payment_method_details&.card&.last4
      end

      if card_last4.nil? && invoice.respond_to?(:payment_intent) && invoice.payment_intent.present?
        pi = Stripe::PaymentIntent.retrieve(invoice.payment_intent)
        if pi.respond_to?(:latest_charge) && pi.latest_charge.present?
          charge = Stripe::Charge.retrieve(pi.latest_charge)
          card_last4 = charge.payment_method_details&.card&.last4
        end
      end
    rescue StandardError => e
      Rails.logger.warn("[Stripe Webhook] Could not retrieve card details: #{e.message}")
    end

    {
      plan_name: plan_name,
      amount_paid: amount_cents ? format_amount(amount_cents, currency) : nil,
      card_last4: card_last4,
      period_end: item&.current_period_end ? Time.at(item.current_period_end).strftime("%B %d, %Y") : nil,
      invoice_pdf: invoice.respond_to?(:invoice_pdf) ? invoice.invoice_pdf : nil
    }
  rescue StandardError => e
    Rails.logger.warn("[Stripe Webhook] Failed to extract invoice data: #{e.message}")
    {}
  end

  def format_amount(cents, currency = "USD")
    amount = cents / 100.0
    "$#{'%.2f' % amount} #{currency}"
  end
end
