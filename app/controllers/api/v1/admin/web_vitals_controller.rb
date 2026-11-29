module Api
  module V1
    module Admin
      # Page speed from real visits, for thin.ly staff (admins only): p75 of
      # each Core Web Vital against the creator-page targets
      # (CREATOR_PAGES.md §12).
      #
      #   GET /api/v1/admin/web_vitals?days=7|28|90
      class WebVitalsController < ApplicationController
        skip_before_action :verify_authenticity_token
        before_action :authenticate_user!
        before_action :require_admin

        WINDOWS = [ 7, 28, 90 ].freeze

        def index
          days = WINDOWS.include?(params[:days].to_i) ? params[:days].to_i : 28
          render json: WebVitals.report(days: days)
        end

        private

        def require_admin
          head :not_found unless current_user.admin?
        end
      end
    end
  end
end
