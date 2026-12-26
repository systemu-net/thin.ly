module Api
  module V1
    # Public, by-handle profile read endpoint (thin.ly/@handle). No auth is
    # required, but current_user is read opportunistically to set is_owner and
    # to let an owner "view as visitor". Privacy is enforced HERE, server-side.
    class PublicProfilesController < ApplicationController
      skip_before_action :verify_authenticity_token

      # GET /api/v1/profiles/:handle
      def show
        @profile = Profile.find_by_handle(params[:handle])
        return render json: { error: "Profile not found" }, status: :not_found unless @profile

        @is_owner = current_user.present? && current_user.id == @profile.user_id

        # Private profiles return only a placeholder payload — never the bio,
        # links or socials. Their owner gets the whole page, to edit it where
        # it's shown.
        @private = !@profile.is_public? && !@is_owner

        unless @private
          @following = current_user.present? && !@is_owner && Follow.exists?(follower_id: current_user.id, profile_id: @profile.id)
          @profile_links = @profile.public_profile_links
          @spark = LinkClickSeriesService.call(@profile_links.map(&:link_id), days: 7)
          # thin.ly Support: nil unless a visitor could really pay here.
          @support = SupportPayments::PublicBlock.for(@profile)
          @shop = ShopListing.storefront(@profile)
          # Creator pages, phase 2: the first page of the grid comes with the
          # profile, so the page paints in one request.
          access = PostAccess.new(@profile, current_user)
          if PublicPosts.visible_to?(@profile, current_user)
            @grid = PublicPosts.page(@profile, access: access, viewer: current_user)
            @posts_count = PublicPosts.scope(@profile).count
            @exclusives_count = PublicPosts.scope(@profile).where(audience: "members").count if @profile.members_enabled?
            @highlights = PublicPosts.highlights(@profile)
          end
          # Phase 3: the tiers a visitor can join, and their own membership.
          if @profile.members_enabled?
            @tiers = @profile.membership_tiers.active.to_a
            @membership = access.membership
            @members_live = @support.present?
          end
        end

        render :show, status: :ok
      end

      # GET /api/v1/profiles/:handle/qr
      # A scannable QR (SVG) for the profile URL — "scan to connect". Served as
      # an image so it can be used directly in an <img>. Public profiles only.
      def qr
        require "rqrcode"
        profile = Profile.find_by_handle(params[:handle])
        return head :not_found unless profile&.is_public?

        svg = RQRCode::QRCode.new(profile.public_url, level: :m).as_svg(
          color: "15151b",
          shape_rendering: "crispEdges",
          module_size: 5,
          standalone: true,
          use_path: true,
          viewbox: true
        )

        expires_in 1.hour, public: true
        render body: svg, content_type: "image/svg+xml"
      end
    end
  end
end
