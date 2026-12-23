module Api
  module V1
    # Search and #tag pages (CREATOR_PAGES.md, Phase 6). No account
    # needed; signed in, nothing turns up across a block. Discovery decides
    # what can be found.
    #
    #   GET /api/v1/search?q=          → { people: [...], tags: [...] } (empty q: { popular_tags })
    #   GET /api/v1/tags/:name?cursor= → { tag: { name, posts_count }, posts: [{ handle, display_name, avatar_url, tile }], next_cursor }
    class DiscoveryController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :throttle

      SEARCHES_PER_MINUTE = 90

      def search
        result = Discovery.search(params[:q], viewer: current_user)
        render json: {
          people: result[:people].map { |profile| person(profile) },
          tags: result[:tags],
          popular_tags: result[:popular_tags]
        }.compact
      end

      def tag
        page = Discovery.tag_page(params[:name], viewer: current_user, cursor: params[:cursor])
        return render json: { error: "That isn't a tag." }, status: :not_found unless page

        batch = EngagementBatch.new(page[:posts], current_user)
        render json: {
          tag: { name: page[:name], posts_count: page[:count] },
          posts: page[:posts].map do |post|
            profile = post.profile
            avatar = profile.user.avatar
            {
              handle: profile.handle,
              display_name: profile.display_name.presence || profile.handle,
              avatar_url: avatar.present? ? avatar.url : nil,
              tile: PostPresenter.tile(post, access: batch.access_for(profile))
            }
          end,
          next_cursor: page[:next_cursor]
        }
      end

      private

      # Search runs on every keystroke (the client waits a moment between).
      def throttle
        return if RequestThrottle.allow?("discovery:#{request.remote_ip}", limit: SEARCHES_PER_MINUTE, period: 60)

        render json: { error: "That's a lot of searching. Try again in a minute." }, status: :too_many_requests
      end

      def person(profile)
        avatar = profile.user.avatar
        {
          handle: profile.handle,
          display_name: profile.display_name.presence || profile.handle,
          avatar_url: avatar.present? ? avatar.url : nil,
          verified: profile.verified_badge?,
          official_organization: profile.official_brand&.name,
          bio: profile.bio.to_s.squish.truncate(90).presence,
          followers_count: profile.show_followers? ? profile.followers_count : nil
        }
      end
    end
  end
end
