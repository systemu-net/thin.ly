module SupportPayments
  # Starts a payment from a creator's public page.
  #
  # Writes the Support row as `pending` first — with the amount, thin.ly's fee
  # and the attribution all fixed on our side — then opens a Stripe Checkout
  # Session directly on the creator's connected account. Nothing here marks
  # anything paid; that only ever happens in Support#mark_paid!.
  #
  #   checkout = SupportPayments::Checkout.new(profile: profile, page: page, params: { quantity: 3, cid: "…" })
  #   support, url = checkout.call
  class Checkout
    # The request cannot be turned into a payment; `errors` are safe to show.
    class Invalid < StandardError
      attr_reader :errors

      def initialize(errors)
        @errors = Array(errors)
        super(@errors.to_sentence)
      end
    end

    UTM_KEYS = %w[source medium campaign].freeze

    # `supporter`: the signed-in account paying, if any (fan accounts).
    def initialize(profile:, page:, params:, supporter: nil)
      @profile = profile
      @page = page
      @creator = profile.user
      @account = @creator.creator_account
      @params = params.to_h.with_indifferent_access
      @supporter = supporter if supporter && supporter.id != @creator.id
    end

    # => [ support, checkout_url ]
    def call
      amount, quantity, custom = resolve_amount
      support = build_support(amount, quantity)
      raise Invalid, support.errors.full_messages unless support.save

      session = create_session(support, custom)
      support.update!(stripe_checkout_session_id: session.id)
      [ support, session.url ]
    end

    private

    # ── Amount ───────────────────────────────────────────────────────────────

    # => [ amount_cents, quantity, custom? ]
    def resolve_amount
      if @params[:amount_cents].present?
        raise Invalid, "This page takes support in whole #{@page.unit_name.pluralize} only." unless @page.allow_custom_amount?

        amount = Integer(@params[:amount_cents].to_s, exception: false)
        raise Invalid, "That amount is not a number." if amount.nil?

        check_bounds!(amount)
        [ amount, [ (amount.to_f / @page.unit_price_cents).round, 1 ].max, true ]
      else
        quantity = @params[:quantity].present? ? Integer(@params[:quantity].to_s, exception: false) : Array(@page.suggested_quantities).first || 1
        unless quantity && SupportPage::QUANTITY_RANGE.cover?(quantity)
          raise Invalid, "Choose between #{SupportPage::QUANTITY_RANGE.min} and #{SupportPage::QUANTITY_RANGE.max} #{@page.unit_name.pluralize}."
        end

        amount = quantity * @page.unit_price_cents
        check_bounds!(amount)
        [ amount, quantity, false ]
      end
    end

    def check_bounds!(amount)
      return if (Support::MIN_AMOUNT_CENTS..Support::MAX_AMOUNT_CENTS).cover?(amount)

      raise Invalid, "Support must be between #{SupportPayments.money(Support::MIN_AMOUNT_CENTS, @page.currency)} " \
                     "and #{SupportPayments.money(Support::MAX_AMOUNT_CENTS, @page.currency)}."
    end

    # ── The row ──────────────────────────────────────────────────────────────

    def build_support(amount, quantity)
      click = attributed_click
      link = click&.link
      fee = SupportPayments.fee_cents(amount, PlanEntitlements.support_fee(@creator)[:bps])

      Support.new(
        support_page: @page, profile: @profile, user: @creator,
        amount_cents: amount, currency: @page.currency, quantity: quantity, platform_fee_cents: fee,
        supporter_user: @supporter,
        supporter_name: clean(@params[:name], 60) || @supporter&.profile&.display_name.presence,
        message: clean(@params[:message], 500, squish: false),
        is_private: ActiveModel::Type::Boolean.new.cast(@params[:private]) == true,
        click: click, link: link, link_campaign_id: link&.link_campaign_id, campaign_channel_id: link&.campaign_channel_id,
        utm: clean_utm, referrer: clean(@params[:referrer], 500),
        post: supported_post
      )
    end

    # "Support this post": only one of this creator's own published posts.
    def supported_post
      code = @params[:post_code].to_s
      return nil unless code.match?(/\A[A-Za-z0-9]{1,40}\z/)

      @profile.posts.published.find_by(code: code)
    end

    # The click that brought this supporter — honoured only when it happened on
    # one of the creator's own links. Anyone can type a click id into a URL;
    # nobody may credit their support to a stranger's link.
    def attributed_click
      uid = @params[:cid].to_s
      return nil unless uid.match?(/\A[A-Za-z0-9_-]{8,40}\z/)

      Click.joins(:link).where(links: { user_id: @creator.id }).find_by(uid: uid)
    end

    def clean_utm
      raw = @params[:utm]
      raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
      return {} unless raw.is_a?(Hash)

      raw.stringify_keys.slice(*UTM_KEYS).transform_values { |v| clean(v, 120) }.compact
    end

    def clean(value, max, squish: true)
      text = value.to_s.gsub(/[[:cntrl:]&&[^\n]]/, " ")
      text = squish ? text.squish : text.strip
      text.first(max).presence
    end

    # ── Stripe ───────────────────────────────────────────────────────────────

    # A direct charge: the session lives on the creator's account, the creator
    # is the merchant, and thin.ly takes only `application_fee_amount`.
    def create_session(support, custom)
      metadata = { kind: "support", support_id: support.id.to_s, handle: @profile.handle }
      payment_intent_data = { metadata: metadata }
      # Stripe rejects a zero fee; on the plan with no fee, simply send none.
      payment_intent_data[:application_fee_amount] = support.platform_fee_cents if support.platform_fee_cents.positive?

      Stripe::Checkout::Session.create(
        {
          mode: "payment",
          line_items: [ {
            quantity: 1,
            price_data: {
              currency: support.currency.downcase,
              unit_amount: support.amount_cents,
              product_data: { name: product_name(support, custom) }
            }
          } ],
          payment_intent_data: payment_intent_data,
          metadata: metadata,
          success_url: "#{SupportPayments.app_host}/@#{@profile.handle}?support=success&session_id={CHECKOUT_SESSION_ID}",
          cancel_url: "#{SupportPayments.app_host}/@#{@profile.handle}?support=cancelled"
        },
        { stripe_account: @account.stripe_account_id, idempotency_key: "thinly-support-#{support.id}" }
      )
    rescue Stripe::StripeError => e
      support.update_columns(status: "failed", updated_at: Time.current)
      Rails.logger.error("[Support #{support.id}] checkout session failed: #{e.class}: #{e.message}")
      raise Unavailable, "Payments are unavailable right now. Nothing was charged — try again in a moment."
    end

    def product_name(support, custom)
      return "Support for @#{@profile.handle}" if custom

      "#{support.quantity} #{@page.unit_name.pluralize(support.quantity)} for @#{@profile.handle}"
    end
  end
end
