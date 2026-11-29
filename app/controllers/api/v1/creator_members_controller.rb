module Api
  module V1
    # The creator's members (CREATOR_PAGES.md §3, phase 3): who, which tier,
    # since when, what they've paid in all, and where they came from.
    #
    #   GET /api/v1/members?status=current|ended&page=
    class CreatorMembersController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      PAGE_SIZE = 50

      def index
        profile = current_user.profile
        return render json: { error: "Memberships aren't switched on for your page yet." }, status: :forbidden unless profile&.members_enabled?

        status = params[:status] == "ended" ? "ended" : "current"
        page = params[:page].to_i.clamp(1, 1000)
        scope = profile.memberships.includes(:tier, :link, :post, member: :profile)
        scope = status == "ended" ? scope.where(status: "canceled") : scope.current
        rows = scope.order(started_at: :desc, id: :desc).offset((page - 1) * PAGE_SIZE).limit(PAGE_SIZE + 1).to_a
        current = profile.memberships.current

        render json: {
          members: rows.first(PAGE_SIZE).map { |membership| present(membership) },
          status: status,
          next_page: rows.size > PAGE_SIZE ? page + 1 : nil,
          totals: {
            members: current.count,
            monthly_cents: current.sum("CASE WHEN interval = 'year' THEN ROUND(amount_cents / 12.0) ELSE amount_cents END").to_i,
            paid_cents: profile.memberships.sum(:total_paid_cents),
            currency: profile.support_page&.currency || "USD"
          }
        }
      end

      private

      def present(membership)
        member = membership.member
        {
          id: membership.id,
          name: member.profile&.display_name.presence || member.email.split("@").first,
          handle: member.profile&.is_public? ? member.profile.handle : nil,
          email: member.email,
          label: membership.label,
          kind: membership.kind,
          status: membership.status,
          amount_cents: membership.amount_cents,
          currency: membership.currency,
          interval: membership.interval,
          started_at: membership.started_at&.iso8601,
          current_period_end: membership.current_period_end&.iso8601,
          cancel_at_period_end: membership.cancel_at_period_end,
          ended_at: membership.ended_at&.iso8601,
          total_paid_cents: membership.total_paid_cents,
          source: source(membership)
        }
      end

      def source(membership)
        if membership.post
          { kind: "post", label: membership.post.caption.to_s.squish.truncate(40).presence || "A photo post", code: membership.post.code }
        elsif membership.link
          { kind: "link", label: "thin.ly/#{membership.link.lookup_code}" }
        else
          { kind: "direct", label: "Your page" }
        end
      end
    end
  end
end
