module Api
  module V1
    class ShopChannelsController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :creator_only
      before_action :set_listing, except: :report

      def create
        name = params[:name].to_s.squish
        if name.casecmp?("Unattributed")
          return render json: { error: "Unattributed is reserved for sales with no recorded source." }, status: :unprocessable_content
        end
        if name.blank? || name.length > 48 || name.match?(/[[:cntrl:]]/)
          return render json: { error: "Choose a channel name of 1 to 48 characters." }, status: :unprocessable_content
        end
        return head :too_many_requests unless RequestThrottle.allow?("shop:channel:#{current_user.id}", limit: 30, period: 60)

        plan = current_user.plan
        link = plan.with_lock do
          existing = @listing.channel_links.find_by("lower(shop_channel) = lower(?)", name)
          next existing if existing
          if plan.links_limit_exceeded?
            return render json: PlanFit.limit_reached(current_user, "links", used: plan.links_created_within_last_30_days,
                                                       allowed: plan.links, frees_up_at: PlanFit.frees_up_at(plan, "Link")), status: :too_many_requests
          end
          if @listing.channel_links.count >= 51
            return render json: { error: "This item already has 50 custom channels." }, status: :unprocessable_content
          end

          created = @listing.create_channel!(name)
          plan.api_requests.create!(logable: created)
          created
        end
        render json: link.shop_details
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      def qr
        link = @listing.channel_links.find_by(lookup_code: params[:code].to_s)
        return head :not_found unless link
        return head :too_many_requests unless RequestThrottle.allow?("shop:qr:#{current_user.id}", limit: 120, period: 60)

        require "rqrcode"
        svg = RQRCode::QRCode.new("#{link.thinly_url}?r=qr", level: :m).as_svg(
          color: "15151b", fill: "ffffff", offset: 24, module_size: 6, shape_rendering: "crispEdges",
          standalone: true, use_path: true, viewbox: true
        )
        render body: svg, content_type: "image/svg+xml"
      end

      def report
        listings = current_profile.shop_listings
        listings = listings.where(id: params[:listing_id].to_s) if params[:listing_id].present?
        period = params[:period].presence || "all"
        return head :bad_request unless ShopReport::PERIODS.key?(period)

        currencies = listings.distinct.order(:currency).pluck(:currency)
        currency = params[:currency].presence || currencies.first
        return head :not_found unless currencies.include?(currency)

        render json: { currency: currency, rows: ShopReport.new(listings.where(currency: currency), period).call }
      end

      private

      def creator_only
        no_store
        head :forbidden if current_user.fan?
      end

      def set_listing
        @listing = current_profile.shop_listings.find_by(id: params[:shop_listing_id])
        head :not_found unless @listing
      end
    end
  end
end
