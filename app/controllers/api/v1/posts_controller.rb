module Api
  module V1
    # A creator's own posts (CREATOR_PAGES.md §2, phase 2): the composer and the
    # posts manager. Everything is looked up through the signed-in creator's
    # profile, so no id from the client can reach anyone else's post.
    #
    #   GET    /api/v1/posts            ?status=published|scheduled|draft|archived&page=
    #   POST   /api/v1/posts            { caption, photo_ids, alt_texts, aspect, ask_for_support,
    #                                     show_support_count, status, scheduled_at, pinned }
    #   GET    /api/v1/posts/:id
    #   PATCH  /api/v1/posts/:id        the same fields
    #   DELETE /api/v1/posts/:id
    #   GET    /api/v1/posts/lookup     ?codes=a,b             the creator's posts by code (their page's
    #                                                          tiles carry no ids or numbers)
    #   GET    /api/v1/posts/calendar   ?from=&to=             what went out and what's waiting, by day
    #                                                          (Phase 6; up to CALENDAR_DAYS at a time)
    #   POST   /api/v1/posts/describe   { photo_ids }          → alt text for each photo (free)
    #   POST   /api/v1/posts/caption    { photo_ids, notes }   → a caption and tags (one AI run)
    #
    # Creating takes an Idempotency-Key header (IdempotentRequests), and an
    # API key can create up to PostThrottle::PER_HOUR posts an hour.
    class PostsController < ApplicationController
      include PostsSwitchedOn
      include IdempotentRequests

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :require_posts
      before_action :set_post, only: %i[show update destroy]
      idempotent :create
      # After `idempotent`: a retry that gets its first answer back isn't counted.
      before_action :throttle_api_key, only: :create

      PAGE_SIZE = 30
      LOOKUP_LIMIT = 60
      # The calendar asks for six weeks at most (a month and the days around
      # it); a little more leaves room for a clock change.
      CALENDAR_DAYS = 45
      CALENDAR_LIMIT = 400
      DESCRIBE_PER_HOUR = 60
      ORDER = {
        "published" => { published_at: :desc, id: :desc },
        "scheduled" => { scheduled_at: :asc, id: :asc },
        "draft" => { updated_at: :desc, id: :desc },
        "archived" => { updated_at: :desc, id: :desc }
      }.freeze

      # The local editor needs no original files on our servers. The final
      # export, if attached, still goes through the regular media endpoint.
      def studio
        response.headers["Cache-Control"] = "private, no-store"
        render json: VideoStudio.for(@profile)
      end

      def index
        status = Post::STATUSES.include?(params[:status]) ? params[:status] : "published"
        page = params[:page].to_i.clamp(1, 1000)
        rows = @profile.posts.where(status: status).includes(:photos, :collection_posts, link: :custom_domain)
                       .order(ORDER.fetch(status)).offset((page - 1) * PAGE_SIZE).limit(PAGE_SIZE + 1).to_a
        more = rows.size > PAGE_SIZE
        rows = rows.first(PAGE_SIZE)
        stats = PostPresenter.stats_for(rows)
        render json: {
          posts: rows.map { |post| PostPresenter.studio(post, stats: stats[post.id]) },
          status: status,
          counts: Post::STATUSES.index_with(0).merge(@profile.posts.group(:status).count),
          next_page: more ? page + 1 : nil,
          page_url: @profile.public_url,
          currency: @profile.support_page&.currency || "USD"
        }
      end

      # The creator's own posts by code, any status, with their numbers: what
      # the page's tiles need to show stats and actions to their owner.
      def lookup
        codes = params[:codes].to_s.split(",").map(&:strip).compact_blank.uniq.first(LOOKUP_LIMIT)
        rows = codes.empty? ? [] : @profile.posts.where(code: codes).includes(:photos, :collection_posts, link: :custom_domain).to_a
        stats = PostPresenter.stats_for(rows)
        render json: {
          posts: rows.map { |post| PostPresenter.studio(post, stats: stats[post.id]) },
          counts: Post::STATUSES.index_with(0).merge(@profile.posts.group(:status).count),
          currency: @profile.support_page&.currency || "USD"
        }
      end

      # The calendar (Phase 6): posts that went out (published, or archived
      # since) by when they went out, and posts waiting to go out (scheduled)
      # by when they will, from `from` up to `to`. Both are instants (ISO 8601):
      # the calendar sends the edges of its days in the creator's own time
      # zone. Drafts have no day; the calendar lists them from `index`.
      def calendar
        from = instant(params[:from])
        to = instant(params[:to])
        unless from && to && from < to && to - from <= CALENDAR_DAYS.days
          return render json: { error: "Show up to #{CALENDAR_DAYS} days at a time." }, status: :unprocessable_content
        end

        rows = @profile.posts.on_calendar(from, to).includes(:photos, link: :custom_domain).limit(CALENDAR_LIMIT + 1).to_a
        more = rows.size > CALENDAR_LIMIT
        rows = rows.first(CALENDAR_LIMIT)
        stats = PostPresenter.stats_for(rows)
        render json: {
          posts: rows.map { |post| PostPresenter.calendar(post, stats: stats[post.id]) },
          more: more,
          counts: Post::STATUSES.index_with(0).merge(@profile.posts.group(:status).count),
          page_url: @profile.public_url,
          currency: @profile.support_page&.currency || "USD"
        }
      end

      def show
        render json: { post: present(@post) }
      end

      def create
        post = @profile.posts.new(user: current_user)
        PostComposer.new(post, user: current_user).call(compose_params)
        render json: { post: present(post.reload) }, status: :created
      rescue PostComposer::Invalid => e
        render json: { error: e.message, errors: e.errors }, status: :unprocessable_content
      end

      def update
        PostComposer.new(@post, user: current_user).call(compose_params)
        render json: { post: present(@post.reload) }
      rescue PostComposer::Invalid => e
        render json: { error: e.message, errors: e.errors }, status: :unprocessable_content
      end

      def destroy
        @post.destroy!
        head :no_content
      end

      def describe
        return render json: { alt_texts: {}, available: false } unless PostCopilot.configured?

        unless RequestThrottle.allow?("posts:describe:#{current_user.id}", limit: DESCRIBE_PER_HOUR, period: 1.hour.to_i)
          return render json: { error: "That's a lot of photos for now. Try again in a while." }, status: :too_many_requests
        end

        subjects = {}
        alt_texts = PostCopilot.new(user: current_user).describe(own_photos) do |id, subject|
          subjects[id] = subject
        end
        render json: { alt_texts: alt_texts, subjects: subjects, available: true }
      rescue PostCopilot::Unavailable => e
        render json: { error: e.message, available: true }, status: :service_unavailable
      end

      def caption
        return render json: { error: "Suggestions aren't switched on here yet.", ai: ai_status }, status: :service_unavailable unless PostCopilot.configured?

        unless PlanEntitlements.allowed?(current_user, :ai_runs)
          return render json: { error: PlanEntitlements.upgrade_message(current_user, :ai_runs), upgrade: true, ai: ai_status },
                        status: :too_many_requests
        end

        suggestion = PostCopilot.new(user: current_user).caption(own_photos, notes: params[:notes])
        render json: suggestion.merge(ai: ai_status)
      rescue PostCopilot::Unavailable => e
        render json: { error: e.message, ai: ai_status }, status: :service_unavailable
      end

      private

      def set_post
        @post = @profile.posts.find_by(id: params[:id])
        render json: { error: "Post not found" }, status: :not_found unless @post
      end

      # Per API key; the composer in the browser isn't counted.
      def throttle_api_key
        return unless current_api_key
        return if PostThrottle.allow?(user: current_user, api_key: current_api_key)

        response.set_header("Retry-After", PostThrottle.retry_after.to_s)
        render json: { error: PostThrottle::MESSAGE }, status: :too_many_requests
      end

      def present(post)
        PostPresenter.studio(post, stats: PostPresenter.stats_for([ post ])[post.id])
      end

      # An ISO 8601 instant ("2026-11-01T04:00:00.000Z"), or nil.
      def instant(value)
        Time.iso8601(value.to_s)
      rescue ArgumentError
        nil
      end

      # The creator's own photos, in the order asked for.
      def own_photos
        ids = Array(params[:photo_ids]).map(&:to_i).uniq.first(Post::MAX_PHOTOS)
        found = current_user.media_assets.where(kind: "image", id: ids).index_by(&:id)
        ids.filter_map { |id| found[id] }
      end

      def ai_status
        { remaining: PlanEntitlements.remaining(current_user, :ai_runs), limit: PlanEntitlements.limit(current_user, :ai_runs) }
      end

      def compose_params
        permitted = params.permit(:caption, :aspect, :ask_for_support, :show_support_count, :comments_mode, :status, :scheduled_at, :pinned,
                                  :audience, :min_tier_id, :public_preview, photo_ids: [], alt_texts: {})
        permitted.to_h.tap do |h|
          h["photo_ids"] = [] if params.key?(:photo_ids) && params[:photo_ids].blank?
        end
      end
    end
  end
end
