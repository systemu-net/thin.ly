# The listing version is the quote the customer actually saw. Never accept
# an amount, file, or connected account supplied by the browser.
class ShopCheckout
  Invalid = Class.new(StandardError)

  def initialize(listing:, buyer:, version:, brief:, cid: nil, guest_key: nil)
    @listing = listing
    @buyer = buyer
    @version = version.to_s
    @cid = cid.to_s
    @brief = brief.to_s.strip if listing.commission?
    @guest_key = guest_key.to_s unless buyer
  end

  def call
    profile = @listing.profile
    if @buyer
      raise Invalid, "You can't purchase this item." if profile.user_id == @buyer.id || Block.between?(@buyer, profile.user)
    elsif @listing.kind != "download" || !@guest_key.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i)
      raise Invalid, "Guest checkout requires a digital download and a valid checkout reference."
    end
    raise Invalid, "This shop isn't taking orders." unless ShopListing.ready?(profile)

    order, existing = reserve(profile.user)
    if existing
      return resume(order) if order.stripe_checkout_session_id.present?

      raise Invalid, "Checkout is already starting. Please wait a moment."
    end

    session = create_session(order, profile.handle)
    order.update!(stripe_checkout_session_id: session.id)
    session.url
  rescue Stripe::StripeError => e
    # A connection failure may mean Stripe created a session but no URL was
    # sent to the customer. No checkout can be used until the ID is stored.
    order&.update!(status: "failed") if order && !existing && !order.stripe_checkout_session_id
    Rails.logger.warn("[Shop checkout] #{e.class}")
    raise SupportPayments::Unavailable, "Couldn't open checkout right now. Try again later."
  end

  private

  def reserve(creator)
    @listing.with_lock do
      raise Invalid, "This listing changed. Reload the page to review it." unless @listing.published? && @listing.lock_version.to_s == @version

      scope = @listing.shop_orders.where(buyer: @buyer, guest_key: @guest_key)
      if !@listing.commission? && scope.exists?(status: "delivered")
        raise Invalid, "Already purchased. Check your checkout email for the download link." unless @buyer

        raise Invalid, "You already own this. Open Purchases to download it."
      end

      pending = scope.find_by(status: "pending", brief: @brief)
      if pending && pending.stripe_checkout_session_id.nil? && pending.created_at < 10.minutes.ago
        pending.update!(status: "failed")
        pending = nil
      end
      next [ pending, true ] if pending

      snapshot = @listing.slice(:kind, :title, :description, :amount_cents, :currency, :delivery_days, :file_key, :filename)
      fee = SupportPayments.fee_cents(@listing.amount_cents, PlanEntitlements.support_fee(creator)[:bps])
      order = @listing.shop_orders.build(snapshot.merge(buyer: @buyer, guest_key: @guest_key, brief: @brief, platform_fee_cents: fee,
                                                       stripe_account_id: creator.creator_account.stripe_account_id))
      if @cid.match?(/\A[A-Za-z0-9_-]{8,40}\z/)
        order.click_uid = @cid
        order.resolve_source
      end
      order.save!
      [ order, false ]
    end
  end

  def resume(order)
    session = Stripe::Checkout::Session.retrieve(order.stripe_checkout_session_id, { stripe_account: order.stripe_account_id })
    if session.status == "open"
      if order.slice(:title, :description, :amount_cents, :currency, :delivery_days, :file_key) ==
         @listing.slice(:title, :description, :amount_cents, :currency, :delivery_days, :file_key) &&
         order.stripe_account_id == @listing.profile.user.creator_account.stripe_account_id
        return session.url
      end

      # The quote changed. Don't leave two payable sessions for the same download.
      session = Stripe::Checkout::Session.expire(session.id, {}, { stripe_account: order.stripe_account_id })
    end

    order.settle!(session)
    return call if order.status == "failed"

    raise Invalid, "A checkout already finished. Check your email before paying again." unless @buyer

    raise Invalid, "A checkout already finished. Check Purchases before paying again."
  end

  def create_session(order, handle)
    metadata = { kind: "shop", order_id: order.id.to_s }
    intent = { metadata: metadata }
    intent[:application_fee_amount] = order.platform_fee_cents if order.platform_fee_cents.positive?
    Stripe::Checkout::Session.create(
      {
        mode: "payment", customer_email: @buyer&.email, metadata: metadata, payment_intent_data: intent,
        line_items: [ { quantity: 1, price_data: { currency: order.currency.downcase, unit_amount: order.amount_cents,
                                                   product_data: { name: order.title } } } ],
        success_url: "#{SupportPayments.app_host}/@#{handle}?shop=#{@buyer ? 'success' : 'guest'}&session_id={CHECKOUT_SESSION_ID}#shop",
        cancel_url: "#{SupportPayments.app_host}/@#{handle}?shop=cancelled#shop"
      }.compact,
      { stripe_account: order.stripe_account_id, idempotency_key: "thinly-shop-#{order.id}" }
    )
  end
end
