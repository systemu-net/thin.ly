module Api
  module V1
    # The supporter's side of thin.ly Support, on a creator's public page. No
    # account, no sign-in: pick an amount, pay on Stripe, come back.
    #
    #   POST /api/v1/profiles/:handle/support             start a payment → { url }
    #   GET  /api/v1/profiles/:handle/support/confirm     back from Stripe → status
    #   GET  /api/v1/profiles/:handle/support/supporters  the supporters wall, a page at a time
    class ProfileSupportsController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :require_platform
      before_action :set_profile

      def create
        unless RequestThrottle.allow?("support:checkout:#{request.remote_ip}", limit: 20, period: 60)
          return render json: { errors: [ "Too many attempts. Give it a minute and try again." ] }, status: :too_many_requests
        end

        page = SupportPayments.live_page(@profile)
        return render json: { error: "This page is not taking support right now." }, status: :not_found unless page
        # The page's owner sees their card but never pays on it (their page
        # disables the button; this covers anything else that sends their token).
        return render json: { error: "That's your own page." }, status: :forbidden if current_user&.id == @profile.user_id
        if current_user && Block.between?(current_user, @profile.user)
          return render json: { error: "You can't support this page." }, status: :forbidden
        end

        _support, url = SupportPayments::Checkout.new(
          profile: @profile, page: page, params: checkout_params, supporter: current_user
        ).call
        render json: { url: url }, status: :created
      rescue SupportPayments::Checkout::Invalid => e
        render json: { errors: e.errors }, status: :unprocessable_content
      rescue SupportPayments::Unavailable => e
        render json: { error: e.message }, status: :service_unavailable
      end

      # The browser is back from Stripe with a session id. The id only selects
      # which row to look at: whether it is paid is asked of Stripe, on the
      # creator's own account, and decided in Support#mark_paid!.
      def confirm
        unless RequestThrottle.allow?("support:confirm:#{request.remote_ip}", limit: 60, period: 60)
          return render json: { error: "Too many attempts. Give it a minute and try again." }, status: :too_many_requests
        end

        session_id = params[:session_id].to_s
        support = session_id.present? ? Support.find_by(profile_id: @profile.id, stripe_checkout_session_id: session_id) : nil
        return render json: { error: "We could not find that payment." }, status: :not_found unless support

        settle(support) if support.pending?

        render json: {
          status: support.paid? ? "paid" : (support.pending? ? "pending" : "failed"),
          thank_you_message: support.support_page.thank_you_message.presence || "Thank you — @#{@profile.handle} has been told.",
          support: {
            name: support.supporter_name,
            quantity: support.quantity,
            amount_cents: support.amount_cents,
            currency: support.currency
          }
        }
      end

      # The rest of the supporters wall, in the visitor's chosen order. The
      # first page already comes with the profile; entries are built exactly
      # as there (SupportPayments::PublicBlock.entry), so a private supporter
      # stays "Someone" on every page.
      def supporters
        unless RequestThrottle.allow?("support:wall:#{request.remote_ip}", limit: 60, period: 60)
          return render json: { error: "Too many requests. Give it a minute and try again." }, status: :too_many_requests
        end

        support_page = SupportPayments.live_page(@profile)
        return render json: { error: "This page is not taking support right now." }, status: :not_found unless support_page

        block = SupportPayments::PublicBlock
        sort = block::SORTS.include?(params[:sort]) ? params[:sort] : "newest"
        number = params[:page].to_i.clamp(1, 100)
        unless support_page.show_supporters?
          return render json: { supporters: [], sort: sort, page: number, total: 0, next_page: nil }
        end

        feed = block.feed(support_page, sort: sort)
        total = feed.count
        rows = feed.offset((number - 1) * block::PAGE_SIZE).limit(block::PAGE_SIZE)
        render json: {
          supporters: rows.map { |support| block.entry(support) },
          sort: sort, page: number, total: total,
          next_page: number * block::PAGE_SIZE < total && number < 100 ? number + 1 : nil
        }
      end

      private

      def require_platform
        return if SupportPayments.enabled?

        render json: { error: SupportPayments::DISABLED_MESSAGE }, status: :service_unavailable
      end

      def set_profile
        @profile = Profile.find_by_handle(params[:handle])
        render json: { error: "Profile not found" }, status: :not_found unless @profile&.is_public?
      end

      def checkout_params
        params.permit(:quantity, :amount_cents, :name, :message, :private, :cid, :referrer, :post_code, utm: {}).to_h
      end

      # Stripe being unreachable is not the supporter's problem: the answer is
      # simply "still pending", and the webhook settles it.
      def settle(support)
        account = support.user.creator_account
        return unless account

        session = Stripe::Checkout::Session.retrieve(support.stripe_checkout_session_id, { stripe_account: account.stripe_account_id })
        support.mark_paid!(session)
        support.mark_failed! if session.status == "expired"
        support.reload
      rescue Stripe::StripeError => e
        Rails.logger.warn("[Support #{support.id}] confirm could not reach Stripe: #{e.class}: #{e.message}")
      end
    end
  end
end
