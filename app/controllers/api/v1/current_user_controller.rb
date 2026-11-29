
module Api
  module V1
    class CurrentUserController < ApplicationController
      before_action :authenticate_user!

      def index
        @plan = current_user.plan
        @features = %i[links qr_codes brand_pages].map do |feature|
          {
            name: feature,
            limit: @plan.send(feature),
            used: @plan.send("#{feature}_created_within_last_30_days")
          }
        end
        # Guided campaigns only: link groups don't count toward the plan.
        @features << {
          name: :campaigns,
          limit: @plan.campaigns,
          used: @plan.campaigns_used(current_user)
        }
        # Posts waiting to go out, for the composer and the calendar (limit
        # nil: no cap on this plan).
        @features << {
          name: :scheduled_posts,
          limit: PlanEntitlements.limit(current_user, :scheduled_posts),
          used: PlanEntitlements.used(current_user, :scheduled_posts)
        }
        # AI copy runs this month (alt text is free), for the plans page.
        @features << {
          name: :ai_runs,
          limit: PlanEntitlements.limit(current_user, :ai_runs),
          used: PlanEntitlements.used(current_user, :ai_runs)
        }
        render :index, status: :ok
      end
    end
  end
end
