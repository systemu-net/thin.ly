module Api
  module V1
    # The getting-started guide on Home (FirstWeek.guide).
    class GettingStartedController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      # GET /api/v1/getting_started
      def show
        render json: FirstWeek.guide(current_user), status: :ok
      end

      # POST /api/v1/getting_started/hide
      def hide
        FirstWeek.hide!(current_user)
        render json: FirstWeek.guide(current_user.reload), status: :ok
      end
    end
  end
end
