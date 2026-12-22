module Api
  module V1
    class LinksController < ApplicationController
      before_action :authenticate_user!, only: %i[index search show create update destroy analytics]
      skip_before_action :verify_authenticity_token
      before_action :set_link, only: %i[show update destroy analytics]
      before_action :set_link_for_lookup, only: %i[lookup_code]
      before_action :check_link_authorization, only: %i[show update destroy analytics]
      before_action :check_api_limit, only: %i[create]

      # The Links page: one page of links with each one's week (LinksOverview),
      # the account's week for the strip on top, and the counts behind the
      # filter chips. `state=attention` is the "Needs a look" filter.
      def index
        overview = LinksOverview.new(current_user)
        scope = current_user.links.includes(:qr_codes, :routing_rules, :link_campaign, :campaign_channel, :custom_domain)
        scope = filter_by_state(scope, params[:state])
        scope = scope.where(link_campaign_id: params[:campaign_id]) if params[:campaign_id].present?
        if params[:search].present?
          q = "%#{ActiveRecord::Base.sanitize_sql_like(params[:search].strip)}%"
          scope = scope.where("links.title ILIKE :q OR links.original_url ILIKE :q OR links.lookup_code ILIKE :q", q: q)
        end
        scope = apply_sorting(scope, params[:sort_by], params[:order])

        @pagy, @links = pagy(scope, limit: 25)
        @pagination   = pagy_metadata(@pagy)

        state_counts  = current_user.links.group(:state).count
        @stats = {
          total:        state_counts.values.sum,
          active:       state_counts["active"].to_i,
          paused:       state_counts["paused"].to_i,
          expired:      state_counts["expired"].to_i,
          draft:        state_counts["draft"].to_i,
          total_clicks: current_user.links.sum(:clicks_count),
          attention:    overview.attention_count
        }
        @week = overview.for_links(@links)
        @summary = overview.summary

        render :index, status: :ok
      end

      def search
        query = params[:query]

        if query.blank?
          return render json: { error: "Query parameter is required" }, status: :bad_request
        end

        # The same preloads as #index: the governance fields read each link's
        # custom domain for its short address.
        @links = current_user.links
          .includes(:qr_codes, :routing_rules, :link_campaign, :campaign_channel, :custom_domain)
          .where("original_url ILIKE ? OR title ILIKE ?", "%#{query}%", "%#{query}%")
          .order(created_at: :desc)

        render :index, status: :ok
      end

      def lookup_code
        # Short-code endpoints are a redirect surface, not content. Tell crawlers
        # not to index them and not to follow them as content links — this is
        # what keeps a URL shortener out of Google's "doorway pages" bucket.
        response.set_header("X-Robots-Tag", "noindex, nofollow")

        if @link
          # Block unsafe links and show warning page
          if @link.is_safe == false
            return redirect_to thinly_page(unsafe_link_path), allow_other_host: true
          end

          destination = resolve_governance_destination(@link)

          # Nil destination means the link is paused/expired with no fallback URL
          if destination.nil?
            return link_not_found
          end

          # Crawlers and link-preview fetchers always get the plain redirect:
          # they must reach the destination's own title and image, and they are
          # never given a click id or shown a pixel.
          human = !BotDetector.bot?(request.user_agent)

          # A click id lets the destination report a conversion back against
          # this exact click (see TrackingController / ConversionsController).
          click_uid = human && @link.tracks_conversions? ? SecureRandom.urlsafe_base64(12) : nil
          response.set_header("Cache-Control", "private, no-store") if click_uid
          destination = TrackedUrl.with_click_id(destination, click_uid)

          Rails.logger.debug("Redirecting to: #{destination}")
          log_click(@link, click_uid)

          # The bridge navigates from script, so it is only ever used for plain
          # web destinations. Anything else (app deep links, odd schemes) keeps
          # the HTTP redirect, where the browser applies its own scheme rules.
          web_destination = destination.match?(%r{\Ahttps?://}i)
          bridge = human && web_destination ? PixelBridge.for(@link, country: viewer_country) : nil
          if bridge
            render_pixel_bridge(destination, bridge)
          else
            redirect_to destination, allow_other_host: true
          end
        else
          link_not_found
        end
      end

      def show
        if @link
          @qr_codes = @link.qr_codes.includes(:user)
          @clicks = @link.clicks
          render :show, status: :ok
        else
          render json: { error: "Link not found" }, status: :not_found
        end
      end

      def create
        domain, refusal = domain_choice
        return render(**refusal) if refusal

        shortener = Shortener.new(
          link_params[:original_url],
          current_user.id,
          link_params.except(:original_url, :custom_domain_id).to_h.merge(domain)
        )
        @link = shortener.generate_short_link

        if @link.errors.any?
          return render json: { errors: @link.errors.full_messages }, status: :unprocessable_content
        end

        scan_link(@link)
        generate_qr_code(@link)
        log_api_request(@link)
        render :create, status: :created
      end

      def update
        domain, refusal = domain_choice
        return render(**refusal) if refusal

        @link.update(link_params.except(:custom_domain_id).merge(domain.slice(:custom_domain_id)))

        if @link.errors.any?
          return render json: { errors: @link.errors.full_messages }, status: :unprocessable_content
        end

        log_campaign_assignment_change if @link.saved_change_to_link_campaign_id?
        scan_link(@link)
        render :update, status: :ok
      end

      def destroy
        if current_user.id != @link.user_id
          render json: { error: "Unauthorized" }, status: :unauthorized
        end

        if @link.shop_listing_id?
          return render json: { error: "Shop links are permanent. Pause the link or unpublish the listing instead." }, status: :unprocessable_content
        end

        if @link.destroy
          render json: {}, status: :no_content
        else
          render json: { errors: @link.errors.full_messages }, status: :unprocessable_content
        end
      end

      def analytics
        # Date range filtering
        start_date = params[:start_date] ? Date.parse(params[:start_date]) : 30.days.ago
        end_date = params[:end_date] ? Date.parse(params[:end_date]) : Date.today

        # Base query for the date range
        clicks_in_range = @link.clicks.where(created_at: start_date.beginning_of_day..end_date.end_of_day)

        # Summary statistics
        @total_clicks = clicks_in_range.count
        @human_clicks = clicks_in_range.human_traffic.count
        @bot_clicks = clicks_in_range.bots.count
        @qr_scans = clicks_in_range.qr_scans.count
        @direct_clicks = clicks_in_range.direct_clicks.count

        # Device breakdown
        @device_stats = {
          mobile: clicks_in_range.mobile.count,
          desktop: clicks_in_range.desktop.count,
          tablet: clicks_in_range.tablet.count
        }

        # Top locations (city level)
        @top_cities = clicks_in_range.human_traffic
          .where.not(city: nil)
          .group(:city, :region, :country_name)
          .count
          .sort_by { |_k, v| -v }
          .first(10)
          .map { |(city, region, country), count| { city: city, region: region, country: country, clicks: count } }

        # Country breakdown
        @countries = clicks_in_range.human_traffic
          .where.not(country_name: nil)
          .group(:country_name)
          .count
          .sort_by { |_k, v| -v }
          .map { |country, count| { country: country, clicks: count } }

        # Browser breakdown
        @browsers = clicks_in_range.human_traffic
          .where.not(browser: nil)
          .group(:browser)
          .count
          .sort_by { |_k, v| -v }
          .map { |browser, count| { browser: browser, clicks: count } }

        # Operating system breakdown
        @operating_systems = clicks_in_range.human_traffic
          .where.not(os: nil)
          .group(:os)
          .count
          .sort_by { |_k, v| -v }
          .map { |os, count| { os: os, clicks: count } }

        # Time series data (daily clicks)
        @daily_clicks = clicks_in_range
          .group("DATE(created_at)")
          .count
          .map { |date, count| { date: date.to_s, clicks: count } }
          .sort_by { |d| d[:date] }

        # Referrer sources — group by domain, human traffic only
        @referrer_sources = clicks_in_range.human_traffic
          .where.not(referrer: [ nil, "" ])
          .group(Arel.sql(
            "CASE WHEN referrer ~ '^https?://' " \
            "THEN regexp_replace(referrer, '^https?://([^/?#]+).*', '\\1') " \
            "ELSE referrer END"
          ))
          .order(Arel.sql("COUNT(*) DESC"))
          .limit(10)
          .count
          .map { |src, cnt| { source: src, clicks: cnt } }

        # Recent clicks with full details (last 20)
        @recent_clicks = clicks_in_range
          .order(created_at: :desc)
          .limit(20)
          .select(:id, :city, :region, :country_name, :device_type, :browser, :os, :is_bot, :source, :created_at)

        render :analytics, status: :ok
      end

      private

      def check_link_authorization
        if current_user.id != @link.user_id
          render json: { error: "Unauthorized" }, status: :unauthorized
        end
      end

      def apply_sorting(scope, sort_by, order)
        # Normalize sort_by parameter
        sort_by = sort_by&.to_s&.downcase
        sort_by ||= "created_at"
        order ||= "desc"

        case sort_by
        when "created_at"
          order == "asc" ? scope.by_created_asc : scope.by_created_desc
        when "clicks", "clicks_count"
          order == "asc" ? scope.by_clicks_asc : scope.by_clicks_desc
        when "last_clicked"
          order == "asc" ? scope.by_last_clicked_asc : scope.by_last_clicked_desc
        when "people", "clicks_7d"
          LinksOverview.order_by_people(scope, direction: order)
        else
          scope.by_created_desc # default
        end
      end

      def filter_by_state(scope, state)
        case state
        when nil, "", "all" then scope
        when "attention" then LinksOverview.needing_attention(scope)
        else scope.where(state: state)
        end
      end

      def log_campaign_assignment_change
        before_id, after_id = @link.saved_change_to_link_campaign_id
        campaign_names = LinkCampaign.where(id: [ before_id, after_id ].compact).pluck(:id, :name).to_h
        before_name = campaign_names[before_id] || "Unassigned"
        after_name = campaign_names[after_id] || "Unassigned"

        @link.governance_logs.create!(
          user: current_user,
          action: "campaign_changed",
          before_state: { link_campaign_id: before_id, campaign_name: before_name },
          after_state: { link_campaign_id: after_id, campaign_name: after_name },
          reason: "#{before_name} → #{after_name}",
          ip_address: request.remote_ip
        )
      end

      def link_params
        params.require(:link).permit(
          :original_url, :title, :description,
          :state, :governance_enabled, :activates_at, :expires_at,
          :click_cap, :expired_redirect_url, :paused_redirect_url,
          :password_protected, :link_campaign_id, :custom_domain_id
        )
      end

      # Which domain a link is shown with, when the request says. Absent: a new
      # link takes the default live domain. Blank: thin.ly. An id: that domain,
      # if it is this account's, live, and the plan includes domains.
      # => [attributes to merge, render options to refuse with (or nil)]
      def domain_choice
        return [ {}, nil ] unless params[:link].respond_to?(:key?) && params[:link].key?(:custom_domain_id)

        chosen = params[:link][:custom_domain_id].presence
        return [ { custom_domain_id: nil, use_default_domain: false }, nil ] unless chosen

        unless PlanEntitlements.limit(current_user, :custom_domains).positive?
          return [ {}, { json: { error: "Links on your own domain come with the #{PlanEntitlements.first_tier_with(:custom_domains).capitalize} plan.", upgrade: true }, status: :too_many_requests } ]
        end
        domain = current_user.custom_domains.live.find_by(id: chosen)
        return [ {}, { json: { errors: [ "That domain isn't live on your account" ] }, status: :unprocessable_content } ] unless domain

        [ { custom_domain_id: domain.id }, nil ]
      end

      def log_click(link, click_uid = nil)
        # Capture the 'r' parameter to track source (e.g., ?r=qr for QR code scans)
        source = params[:r]

        # Extract CloudFront headers for geolocation and device detection
        cloudfront_headers = extract_cloudfront_headers

        ClickJob.perform_async(
          link.lookup_code,
          request.remote_ip,
          request.user_agent,
          request.referrer,
          source,
          cloudfront_headers,
          click_uid
        )
      end

      # Two-letter country from the CDN edge; nil when not behind one (local/dev).
      def viewer_country
        (request.headers["CloudFront-Viewer-Country"].presence ||
         request.headers["CF-IPCountry"].presence).to_s.strip.upcase.presence
      end

      # A minimal page that loads the customer's retargeting pixels and then
      # moves the visitor on. Never cached: each view is one click.
      def render_pixel_bridge(destination, bridge)
        response.set_header("Cache-Control", "no-store")
        @destination = destination
        @destination_host = URI.parse(destination).host rescue nil
        @bridge = bridge
        render "static/pixel_bridge", layout: false, formats: [ :html ]
      end

      def extract_cloudfront_headers
        {
          # Geolocation data
          "country" => request.headers["CloudFront-Viewer-Country"],
          "country_name" => request.headers["CloudFront-Viewer-Country-Name"],
          "city" => request.headers["CloudFront-Viewer-City"],
          "region" => request.headers["CloudFront-Viewer-Country-Region-Name"],
          "postal_code" => request.headers["CloudFront-Viewer-Postal-Code"],
          "latitude" => request.headers["CloudFront-Viewer-Latitude"],
          "longitude" => request.headers["CloudFront-Viewer-Longitude"],
          "timezone" => request.headers["CloudFront-Viewer-Time-Zone"],

          # Device type detection
          "is_mobile" => request.headers["CloudFront-Is-Mobile-Viewer"] == "true",
          "is_tablet" => request.headers["CloudFront-Is-Tablet-Viewer"] == "true",
          "is_desktop" => request.headers["CloudFront-Is-Desktop-Viewer"] == "true",
          "is_android" => request.headers["CloudFront-Is-Android-Viewer"] == "true",
          "is_ios" => request.headers["CloudFront-Is-IOS-Viewer"] == "true",
          "is_smarttv" => request.headers["CloudFront-Is-SmartTV-Viewer"] == "true"
        }
      end

      def scan_link(link)
        LinkScannerJob.perform_async(link.id)
      end

      def generate_qr_code(link)
        QrCodeGeneratorJob.perform_async(link.id)
      end

      def set_link
        @link = Link.find_by(lookup_code: params[:lookup_code])

        render json: { error: "Link not found" }, status: :not_found unless @link
      end

      # On thin.ly every link resolves. On a customer's own domain
      # (go.yourbrand.com) only that customer's links do, so a brand never
      # vouches for someone else's link — see CUSTOM_DOMAINS.md.
      def set_link_for_lookup
        @custom_domain = CustomDomain.serving_for(request.host)
        scope = @custom_domain ? Link.where(user_id: @custom_domain.user_id) : Link
        @link = scope.find_by(lookup_code: params[:lookup_code])
        # Don't render anything here - let lookup_code action handle the response
      end

      # thin.ly's own pages (the unsafe-link warning) live on thin.ly, whatever
      # host the short link was opened on.
      def thinly_page(path)
        @custom_domain ? "#{SalesMessages.app_origin}#{path}" : path
      end

      def link_not_found
        return redirect_to(link_not_found_path) unless @custom_domain
        return redirect_to(@custom_domain.not_found_url, allow_other_host: true) if @custom_domain.not_found_url.present?

        render "custom_domain_hosts/not_found", layout: false, status: :not_found, formats: :html
      end

      # Paused, expired and over its click cap mean the same for every link: the
      # Links page lets anyone pause or expire any link, so a click has to
      # respect it. Routing rules need request details and only exist on links
      # with link controls switched on (`governance_enabled`), so only those
      # pay for building the context.
      def resolve_governance_destination(link)
        return link.resolve_destination unless link.governance_enabled?

        cloudfront = extract_cloudfront_headers
        context = {
          country: cloudfront["country"],
          device_type: detect_device_type(cloudfront),
          referrer: request.referrer,
          timestamp: Time.current
        }
        link.resolve_destination(context)
      end

      def detect_device_type(cf)
        return "mobile"  if cf["is_mobile"]
        return "tablet"  if cf["is_tablet"]
        return "desktop" if cf["is_desktop"]
        "unknown"
      end
    end
  end
end
