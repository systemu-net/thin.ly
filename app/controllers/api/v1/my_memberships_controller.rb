module Api
  module V1
    # The memberships someone holds (CREATOR_PAGES.md §3, phase 3), for Your
    # creators: manage one in Stripe's portal, or stop its post emails.
    #
    #   GET   /api/v1/my/memberships
    #   PATCH /api/v1/my/memberships/:id         { notify_posts }
    #   POST  /api/v1/my/memberships/:id/portal  → { url }
    class MyMembershipsController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :set_membership, only: %i[update portal]

      def index
        rows = current_user.memberships_held.where.not(status: "incomplete").includes(:tier, profile: :user)
                           .order(Arel.sql("CASE WHEN status IN ('active', 'past_due') THEN 0 ELSE 1 END"), started_at: :desc)
        render json: { memberships: rows.map { |membership| present(membership) } }
      end

      def update
        @membership.update!(notify_posts: ActiveModel::Type::Boolean.new.cast(params[:notify_posts]) == true)
        render json: { membership: present(@membership) }
      end

      def portal
        url = Memberships::Portal.url_for(@membership, return_url: "#{SupportPayments.app_host}/following")
        render json: { url: url }
      rescue Memberships::Unavailable => e
        render json: { error: e.message }, status: :service_unavailable
      end

      private

      def set_membership
        @membership = current_user.memberships_held.find_by(id: params[:id])
        render json: { error: "Membership not found" }, status: :not_found unless @membership
      end

      def present(membership)
        profile = membership.profile
        avatar = profile.user.avatar
        {
          id: membership.id,
          label: membership.label,
          status: membership.status,
          amount_cents: membership.amount_cents,
          currency: membership.currency,
          interval: membership.interval,
          current_period_end: membership.current_period_end&.iso8601,
          cancel_at_period_end: membership.cancel_at_period_end,
          started_at: membership.started_at&.iso8601,
          notify_posts: membership.notify_posts,
          creator: {
            handle: profile.handle,
            display_name: profile.display_name.presence || profile.handle,
            avatar_url: avatar.present? ? avatar.url : nil
          }
        }
      end
    end
  end
end
