module Api
  module V1
    # Joining a creator (CREATOR_PAGES.md §3, phase 3): a tier, or "Make this
    # monthly". Needs a thin.ly account — one step with Google or an emailed
    # code — so members-only posts know who's a member and members can manage
    # their membership themselves.
    #
    #   POST /api/v1/profiles/:handle/memberships          { tier_id } | { monthly_amount_cents } → { url }
    #   GET  /api/v1/profiles/:handle/memberships/confirm  ?session_id= — back from Stripe
    class ProfileMembershipsController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :set_profile

      def create
        unless RequestThrottle.allow?("membership:checkout:#{current_user.id}", limit: 10, period: 60)
          return render json: { error: "Too many attempts. Give it a minute and try again." }, status: :too_many_requests
        end

        _membership, url = Memberships::Checkout.new(profile: @profile, member: current_user, params: checkout_params).call
        render json: { url: url }, status: :created
      rescue Memberships::Checkout::Invalid => e
        render json: { error: e.message }, status: :unprocessable_content
      rescue Memberships::Unavailable => e
        render json: { error: e.message }, status: :service_unavailable
      end

      # The session id only picks the row; whether it's paid is asked of Stripe,
      # on the creator's own account.
      def confirm
        membership = @profile.memberships.find_by(member_user_id: current_user.id, stripe_checkout_session_id: params[:session_id].to_s)
        return render json: { error: "We couldn't find that membership." }, status: :not_found unless membership

        settle(membership) if membership.status == "incomplete"
        render json: {
          status: membership.current? ? "active" : (membership.status == "incomplete" ? "pending" : "failed"),
          label: membership.label,
          welcome_note: membership.tier&.welcome_note
        }
      end

      private

      def set_profile
        @profile = Profile.includes(:user).find_by_handle(params[:handle])
        render json: { error: "Profile not found" }, status: :not_found unless @profile
      end

      def checkout_params
        params.permit(:tier_id, :monthly_amount_cents, :cid, :referrer, :post_code, :unlock_post, utm: {}).to_h
      end

      # Stripe being slow isn't the member's problem: "pending" until the
      # webhook settles it.
      def settle(membership)
        account = @profile.user.creator_account
        return unless account

        session = Stripe::Checkout::Session.retrieve(membership.stripe_checkout_session_id, { stripe_account: account.stripe_account_id })
        return unless session.status == "complete" && %w[paid no_payment_required].include?(session.payment_status)

        membership.activate!(subscription_id: session.subscription, customer_id: session.customer)
      rescue Stripe::StripeError => e
        Rails.logger.warn("[Membership #{membership.id}] confirm: #{e.class}: #{e.message}")
      end
    end
  end
end
