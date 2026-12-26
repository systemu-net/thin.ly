module Api
  module V1
    # A creator's posts, as visitors see them (CREATOR_PAGES.md §1, phase 2).
    # No sign-in. Only published posts of public pages with posts switched on;
    # anything else is simply not found. The one exception is the QR code,
    # which works for any post whose link does (scheduled and archived too).
    #
    #   GET  /api/v1/profiles/:handle/posts              ?cursor=   the grid, a page at a time
    #   GET  /api/v1/profiles/:handle/posts/:code        one post, for the viewer
    #                                         ?with=support  and the creator's Support (away from their page)
    #   POST /api/v1/profiles/:handle/posts/:code/view   counts a view (no row per view)
    #   GET  /api/v1/profiles/:handle/posts/:code/qr     the post's QR code (SVG), once its link works
    #   GET  /api/v1/profiles/:handle/posts/:code/share.jpg  its preview image (JPEG)
    #   GET  /api/v1/profiles/:handle/highlights/:id     the posts in one highlight
    class PublicPostsController < ApplicationController
      include PublicPostLookup

      skip_before_action :verify_authenticity_token
      before_action :set_profile
      before_action :set_post, only: %i[show view playback share_image]
      before_action :set_linked_post, only: :qr

      VIEWS_PER_MINUTE = 120
      SHARE_IMAGES_PER_MINUTE = 30

      def index
        exclusives = params[:audience] == "members"
        return head :not_found if exclusives && !@profile.members_enabled?

        render json: PublicPosts.page(@profile, cursor: params[:cursor], access: access, viewer: current_user, exclusives: exclusives)
      end

      # Phase 4: with what this visitor has done (liked, saved, following) and
      # whether they may comment.
      def show
        support = SupportPayments::PublicBlock.card(@profile) if params[:with] == "support" || !access.can_see?(@post)
        post = PostPresenter.full(
          @post, profile: @profile, neighbours: PublicPosts.neighbours(@profile, @post), access: access, support: support,
          reactions: Engagement.reaction_counts_for([ @post ]).fetch(@post.id, {}),
          state: Engagement.states_for([ @post ], current_user)[@post.id], comment_rule: engagement.comment_rule
        )
        # A writer's own held comments count for them, as if they went through.
        post[:comments_count] += @post.comments.held.where(user_id: current_user.id).count if current_user
        # Phase 6: opened away from the creator's page (a #tag's), the post
        # brings what supporting them takes; nil when they aren't taking any.
        # Their own page sends it once, with the page.
        post[:author][:support] = support if params[:with] == "support"
        render json: { post: post }
      end

      # The viewer calls this once per post it shows. The creator's own looks
      # and crawlers aren't counted.
      def view
        return head :no_content if current_user&.id == @profile.user_id || BotDetector.bot?(request.user_agent)
        return head :no_content unless RequestThrottle.allow?("posts:view:#{request.remote_ip}", limit: VIEWS_PER_MINUTE, period: 60)

        PostViews.record(@post, visitor: "#{request.remote_ip}|#{request.user_agent}")
        head :no_content
      end

      def playback
        return head :not_found unless access.can_see?(@post)
        return head :no_content if current_user&.id == @profile.user_id || BotDetector.bot?(request.user_agent)
        return head :too_many_requests unless RequestThrottle.allow?("posts:playback:#{request.remote_ip}", limit: VIEWS_PER_MINUTE, period: 60)

        video = @post.photos.first
        return head :not_found unless video&.video? && video.ready? && video.id.to_s == params[:media_id].to_s

        event = params[:event].to_s
        session_id = params[:playback_id].to_s
        return head :unprocessable_content unless %w[play complete].include?(event) && session_id.match?(/\A[a-zA-Z0-9-]{16,64}\z/)

        PostViews.record_playback(@post, video, session_id, event)
        head :no_content
      end

      def qr
        require "rqrcode"
        svg = RQRCode::QRCode.new(@post.short_url || @post.page_url, level: :m).as_svg(
          color: "15151b", shape_rendering: "crispEdges", module_size: 6, standalone: true, use_path: true, viewbox: true
        )
        expires_in 1.hour, public: true
        render body: svg, content_type: "image/svg+xml"
      end

      # GET /api/v1/profiles/:handle/posts/:code/share.jpg
      # The post's first photo as a JPEG, for link previews: not every app
      # promises to show WebP (WhatsApp doesn't say). Made when asked, then
      # cached for a year; the address carries the photo, so a new first
      # photo is a new address.
      def share_image
        unless RequestThrottle.allow?("posts:share:#{request.remote_ip}", limit: SHARE_IMAGES_PER_MINUTE, period: 60)
          return head :too_many_requests
        end

        # A members-only post has no public preview image.
        return head :not_found if @post.members_only?

        photo = @post.photos.first
        variant = photo && (photo.variants["w1080"] || photo.variants["w640"])
        return head :not_found unless variant

        jpeg = Tempfile.create([ "share-source", ".webp" ]) do |source|
          MediaStorage.backend.download(variant["key"], to: source.path)
          Tempfile.create([ "share", ".jpg" ]) do |out|
            ImageProcessing::MiniMagick.source(source.path).loader(loader: "webp", auto_orient: false)
                                       .saver(quality: 82).convert("jpg").call(destination: out.path)
            File.binread(out.path)
          end
        end
        expires_in 1.year, public: true
        send_data jpeg, type: "image/jpeg", disposition: "inline"
      end

      def highlight
        data = PublicPosts.highlight(@profile, params[:id], access: access)
        return render json: { error: "Highlight not found" }, status: :not_found unless data

        render json: { highlight: data }
      end

      private

      # A QR code works as soon as the post's link does: from the moment it's
      # scheduled ("Its link works from now on"), and after it's archived,
      # when the link lands on the page. The link itself already answers
      # anyone who has it, so its QR code gives nothing more away.
      def set_linked_post
        @post = @profile.posts.where(status: %w[published scheduled archived]).find_by(code: params[:code].to_s)
        render json: { error: "This post isn't here anymore." }, status: :not_found unless @post
      end
    end
  end
end
