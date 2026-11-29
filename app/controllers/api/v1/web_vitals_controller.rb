module Api
  module V1
    # Where a creator page's visitors send how fast it was for them
    # (CREATOR_PAGES.md §12). No sign-in and no cookies: the page kind, the
    # device class and the numbers, nothing else.
    #
    #   POST /api/v1/vitals { page: "profile"|"post", device: "phone"|"desktop",
    #                         metrics: { LCP: 1432.1, INP: 96, CLS: 0.02, FCP: 900, TTFB: 210 } }
    class WebVitalsController < ApplicationController
      skip_before_action :verify_authenticity_token

      PER_MINUTE = 30

      def create
        return head :no_content if BotDetector.bot?(request.user_agent)
        return head :too_many_requests unless RequestThrottle.allow?("vitals:#{request.remote_ip}", limit: PER_MINUTE, period: 60)

        metrics = params[:metrics]
        metrics = metrics.permit(*WebVitals::METRICS.keys).to_h if metrics.respond_to?(:permit)
        counted = metrics.is_a?(Hash) ? WebVitals.record!(page: params[:page].to_s, device: params[:device].to_s, metrics: metrics) : 0
        head(counted.positive? ? :no_content : :unprocessable_content)
      end
    end
  end
end
