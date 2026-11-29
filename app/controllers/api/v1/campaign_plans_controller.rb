module Api
  module V1
    # The parts of the planner that work without an account, so a visitor can
    # see what thin.ly would do with their budget before signing up.
    #
    #   GET  /api/v1/campaign_catalog         goals, audiences, channels, the fleet
    #   POST /api/v1/campaign_plans/preview   brief in, plan out — nothing saved, no AI
    class CampaignPlansController < ApplicationController
      include CampaignBrief

      skip_before_action :verify_authenticity_token

      def catalog
        expires_in 10.minutes, public: true
        render json: CampaignCatalog.as_json.merge(
          pixel_providers: TrackingPixel.catalog,
          # Lets public pages mention only what is actually switched on here.
          # Posts and memberships count only when they're on for every new
          # creator (CREATOR_FEATURES), not just for a few early ones.
          features: {
            support: SupportPayments.enabled?,
            posts: Profile.features_for_everyone.include?("posts"),
            members: Profile.features_for_everyone.include?("members"),
            extension_url: extension_store_url
          }
        )
      end

      def preview
        unless RequestThrottle.allow?("preview:#{request.remote_ip}", limit: 40, period: 60)
          return render json: { error: "Too many plans in a minute. Give it a moment." }, status: :too_many_requests
        end

        brief = brief_from_params
        site = truthy?(params[:inspect]) ? inspect_destination(brief, throttle_key: "inspect:ip:#{request.remote_ip}") : nil
        brief[:site] = site.slice("title", "description", "brand", "audience") if site&.dig("ok")
        brief[:goal] = site["goal"] if brief[:goal].blank? && site&.dig("goal")
        brief[:goal] = "awareness" if brief[:goal].blank?

        plan = CampaignPlanner.new(
          goal: brief[:goal], budget_cents: brief[:budget_cents], destination_url: brief[:destination_url],
          brand_name: brief[:brand_name], offer: brief[:offer], audience: brief[:audience],
          audience_notes: brief[:audience_notes], starts_on: brief[:starts_on], ends_on: brief[:ends_on],
          days: brief[:days], currency: brief[:currency].presence || "USD", site: brief[:site] || {}
        ).call

        render json: { plan: plan, site: site }
      rescue CampaignPlanner::InvalidBrief => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      private

      # The browser extension is mentioned to customers only once there is
      # somewhere to install it from: set EXTENSION_STORE_URL to its Chrome Web
      # Store listing. The value ends up in an href, so only https is passed on.
      def extension_store_url
        url = ENV["EXTENSION_STORE_URL"].to_s.strip
        url.match?(%r{\Ahttps://[^\s"'<>]+\z}) ? url : nil
      end
    end
  end
end
