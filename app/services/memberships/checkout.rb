module Memberships
  # Starts a membership from a creator's page (CREATOR_PAGES.md §10, phase 3):
  # a tier, or "Make this monthly" at the supporter's chosen amount.
  #
  # As with Support, the row is written first (`incomplete`), with the price,
  # thin.ly's fee and the attribution fixed on our side; then a Checkout Session
  # in subscription mode opens on the creator's connected account. Nothing here
  # grants access: that happens when Stripe confirms the first payment.
  #
  #   membership, url = Memberships::Checkout.new(profile:, member:, params: { tier_id: 3 }).call
  class Checkout
    class Invalid < StandardError; end

    UTM_KEYS = %w[source medium campaign].freeze

    def initialize(profile:, member:, params:)
      @profile = profile
      @member = member
      @creator = profile.user
      @params = params.to_h.with_indifferent_access
    end

    # => [ membership, checkout_url ]
    def call
      page = SupportPayments.live_page(@profile)
      raise Unavailable, "This page isn't taking members right now." unless page && @profile.members_enabled?
      raise Invalid, "That's your own page." if @member.id == @creator.id
      raise Invalid, "You can't join this page." if Block.between?(@member, @creator)
      if @profile.memberships.current.exists?(member_user_id: @member.id)
        raise Invalid, "You're already a member. Change or cancel it from Your creators."
      end

      account = @creator.creator_account
      tier, amount, interval = choose(page)
      membership = build(tier, amount, interval, page)
      if unlock_post? && !(PublicPosts.visible?(@profile) && membership.post&.members_only? && membership.covers?(membership.post))
        raise Invalid, "This offer no longer opens the post. Refresh the post to see what's available."
      end
      membership.save!
      session = create_session(membership, tier, page, account)
      membership.update!(stripe_checkout_session_id: session.id)
      [ membership, session.url ]
    end

    private

    # A post code alone is also used for attribution on ordinary profile joins.
    def unlock_post? = ActiveModel::Type::Boolean.new.cast(@params[:unlock_post]) == true

    def choose(page)
      if @params[:tier_id].present?
        tier = @profile.membership_tiers.active.find_by(id: @params[:tier_id])
        raise Invalid, "That tier isn't available." unless tier

        [ tier, tier.price_cents, tier.interval ]
      else
        amount = Integer(@params[:monthly_amount_cents].to_s, exception: false)
        unless amount && (Support::MIN_AMOUNT_CENTS..Support::MAX_AMOUNT_CENTS).cover?(amount)
          raise Invalid, "Monthly support must be between #{SupportPayments.money(Support::MIN_AMOUNT_CENTS, page.currency)} " \
                         "and #{SupportPayments.money(Support::MAX_AMOUNT_CENTS, page.currency)}."
        end

        [ nil, amount, "month" ]
      end
    end

    def build(tier, amount, interval, page)
      click = attributed_click
      link = click&.link
      @profile.memberships.new(
        member: @member, tier: tier, kind: tier ? "tier" : "monthly", status: "incomplete",
        amount_cents: amount, currency: tier&.currency || page.currency, interval: interval,
        platform_fee_bps: PlanEntitlements.support_fee(@creator)[:bps],
        click: click, link: link, link_campaign_id: link&.link_campaign_id, campaign_channel_id: link&.campaign_channel_id,
        post: (@profile.posts.published.find_by(code: @params[:post_code].to_s) if @params[:post_code].present?),
        utm: clean_utm, referrer: @params[:referrer].to_s.squish.first(500).presence
      )
    end

    def create_session(membership, tier, page, account)
      metadata = { kind: "membership", membership_id: membership.id.to_s, handle: @profile.handle }
      subscription_data = { metadata: metadata }
      fee = membership.platform_fee_bps
      subscription_data[:application_fee_percent] = (fee / 100.0).round(2) if fee.positive?

      line_item =
        if tier
          { price: StripeCatalog.tier_price!(tier, account), quantity: 1 }
        else
          {
            quantity: 1,
            price_data: {
              currency: membership.currency.downcase, unit_amount: membership.amount_cents,
              recurring: { interval: "month" }, product: StripeCatalog.monthly_product!(page, account)
            }
          }
        end

      path = unlock_post? ? "#{membership.post.page_path}?unlock" : "/@#{@profile.handle}?membership"
      params = {
        mode: "subscription",
        line_items: [ line_item ],
        client_reference_id: membership.id.to_s,
        metadata: metadata,
        subscription_data: subscription_data,
        success_url: "#{SupportPayments.app_host}#{path}=success&session_id={CHECKOUT_SESSION_ID}",
        cancel_url: "#{SupportPayments.app_host}#{path}=cancelled"
      }
      # The same Stripe customer for the same person on this creator's account.
      earlier = @profile.memberships.where(member_user_id: @member.id).where.not(stripe_customer_id: nil).order(:id).last
      earlier ? params[:customer] = earlier.stripe_customer_id : params[:customer_email] = @member.email

      Stripe::Checkout::Session.create(params, { stripe_account: account.stripe_account_id, idempotency_key: "thinly-membership-#{membership.id}" })
    rescue Stripe::StripeError => e
      membership.update_columns(status: "canceled", updated_at: Time.current)
      Rails.logger.error("[Membership #{membership.id}] checkout failed: #{e.class}: #{e.message}")
      raise Unavailable, "Payments are unavailable right now. Nothing was charged — try again in a moment."
    end

    # As for Support: a click id only counts when it was on the creator's link.
    def attributed_click
      uid = @params[:cid].to_s
      return nil unless uid.match?(/\A[A-Za-z0-9_-]{8,40}\z/)

      Click.joins(:link).where(links: { user_id: @creator.id }).find_by(uid: uid)
    end

    def clean_utm
      raw = @params[:utm]
      raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
      return {} unless raw.is_a?(Hash)

      raw.stringify_keys.slice(*UTM_KEYS).transform_values { |v| v.to_s.squish.first(120) }.compact_blank
    end
  end
end
