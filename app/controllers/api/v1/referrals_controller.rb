module Api
  module V1
    # The customer's invite link and what it has earned them (Referrals).
    class ReferralsController < ApplicationController
      before_action :authenticate_user!

      # GET /api/v1/referrals
      def show
        render json: Referrals.summary(current_user), status: :ok
      end
    end
  end
end
