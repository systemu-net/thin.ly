module Api
  module V1
    # The creator's side of thin.ly Support: connect a Stripe account, set up
    # the page, and see who supported and what brought them.
    #
    #   GET   /api/v1/support                    settings, earnings, sources
    #   PATCH /api/v1/support                    edit the page
    #   POST  /api/v1/support/connect            Stripe onboarding link
    #   POST  /api/v1/support/connect/refresh    re-read the account from Stripe
    #   GET   /api/v1/support/supporters         who supported, newest first
    #   PATCH /api/v1/support/supporters/:id     reply to / hide one
    class CreatorSupportController < ApplicationController
      before_action :authenticate_user!
      skip_before_action :verify_authenticity_token
      before_action :require_platform, only: %i[connect refresh_connect]

      PAGE_FIELDS = %i[
        enabled unit_name unit_emoji unit_price_cents currency allow_custom_amount
        headline support_message thank_you_message goal_title goal_amount_cents show_supporters
      ].freeze

      def show
        render json: dashboard
      end

      def update
        page = current_profile.support_page || current_profile.build_support_page
        attributes = page_params

        if switching_on?(page, attributes) && (problem = reason_it_cannot_go_live)
          return render json: { errors: [ problem ] }, status: :unprocessable_content
        end

        if page.update(attributes)
          render json: dashboard
        else
          render json: { errors: page.errors.full_messages }, status: :unprocessable_content
        end
      end

      def connect
        render json: { url: SupportPayments::Onboarding.new(current_user).link_url }
      rescue SupportPayments::Unavailable => e
        render json: { error: e.message }, status: :service_unavailable
      end

      def refresh_connect
        account = SupportPayments::Onboarding.new(current_user).refresh!
        render json: SupportPayments::Dashboard.account_block(account)
      rescue SupportPayments::Unavailable => e
        render json: { error: e.message }, status: :service_unavailable
      end

      # Paid and refunded support only — a checkout someone abandoned is not a
      # supporter.
      def supporters
        scope = current_user.supports.settled.includes(:link, :link_campaign, :campaign_channel).newest_first
        pagy, records = pagy(scope, limit: 25)

        render json: {
          supporters: records.map { |support| supporter_json(support) },
          pagination: pagy_metadata(pagy).slice(:count, :page, :pages, :next, :prev)
        }
      end

      def update_supporter
        support = current_user.supports.settled.find_by(id: params[:id])
        return render json: { error: "Supporter not found" }, status: :not_found unless support

        attributes = {}
        if params.key?(:reply)
          reply = params[:reply].to_s.strip.presence
          attributes[:reply] = reply
          attributes[:replied_at] = reply ? Time.current : nil
        end
        attributes[:hidden] = ActiveModel::Type::Boolean.new.cast(params[:hidden]) == true if params.key?(:hidden)

        if support.update(attributes)
          render json: supporter_json(support)
        else
          render json: { errors: support.errors.full_messages }, status: :unprocessable_content
        end
      end

      private

      def dashboard
        SupportPayments::Dashboard.new(current_user, current_profile.reload)
      end

      def require_platform
        return if SupportPayments.enabled?

        render json: { error: SupportPayments::DISABLED_MESSAGE }, status: :service_unavailable
      end

      def page_params
        source = params[:page].presence || params
        source.permit(*PAGE_FIELDS, suggested_quantities: [])
      end

      def switching_on?(page, attributes)
        attributes.key?(:enabled) && ActiveModel::Type::Boolean.new.cast(attributes[:enabled]) == true && !page.enabled?
      end

      # A page may only be switched on when a visitor could really pay on it.
      def reason_it_cannot_go_live
        return SupportPayments::DISABLED_MESSAGE unless SupportPayments.enabled?
        return nil if current_user.creator_account&.ready?

        "Connect your Stripe account first — Support can be switched on as soon as Stripe says the account can take payments."
      end

      def supporter_json(support)
        {
          id: support.id,
          name: support.supporter_name,
          email: support.supporter_email,
          amount_cents: support.amount_cents,
          currency: support.currency,
          quantity: support.quantity,
          message: support.message,
          private: support.is_private,
          hidden: support.hidden,
          status: support.status,
          paid_at: support.paid_at,
          source: support.source,
          reply: support.reply,
          replied_at: support.replied_at,
          # Signed in when they paid: the creator can block them (CREATOR_PAGES.md §11).
          has_account: support.supporter_user_id.present?,
          block_id: support.supporter_user_id && block_ids_by_user[support.supporter_user_id]
        }
      end

      def block_ids_by_user
        @block_ids_by_user ||= current_user.blocks_made.pluck(:blocked_id, :id).to_h
      end
    end
  end
end
