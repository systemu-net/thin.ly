module Api
  module V1
    # Which emails a customer gets, switched from inside the app.
    class EmailPreferencesController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      # GET /api/v1/email_preferences
      def show
        render json: payload, status: :ok
      end

      # PATCH /api/v1/email_preferences { weekly_results:, new_supporter:, comments: } (true | false)
      def update
        unless params.key?(:weekly_results) || params.key?(:new_supporter) || params.key?(:comments)
          return render json: { error: "Say which email to change." }, status: :unprocessable_content
        end

        # Phase 4: the email about comments and replies.
        if params.key?(:comments)
          ActivityEmails.set_wanted!(current_user, ActiveModel::Type::Boolean.new.cast(params[:comments]))
        end

        if params.key?(:weekly_results)
          WeeklyResults.set_subscribed!(current_user, ActiveModel::Type::Boolean.new.cast(params[:weekly_results]))
        end
        if params.key?(:new_supporter)
          on = ActiveModel::Type::Boolean.new.cast(params[:new_supporter]) ? true : false
          current_user.update_columns(email_preferences: current_user.email_preferences.to_h.merge(SupportMailer::PREFERENCE => on))
        end
        render json: payload, status: :ok
      end

      private

      def payload
        {
          weekly_results: WeeklyResults.subscribed?(current_user),
          last_weekly_results_at: current_user.last_weekly_results_at&.iso8601,
          new_supporter: SupportMailer.wanted_by?(current_user),
          comments: ActivityEmails.wanted_by?(current_user)
        }
      end
    end
  end
end
