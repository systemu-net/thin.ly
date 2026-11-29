module Api
  module V1
    # Home's morning brief (TodayBrief): the sentence, four numbers, the plan
    # for today, the links that are working and where the plan stands.
    class TodayController < ApplicationController
      before_action :authenticate_user!

      # GET /api/v1/today
      def show
        render json: TodayBrief.for(current_user), status: :ok
      end
    end
  end
end
