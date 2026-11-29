module Api
  module V1
    # Following a creator's page (CREATOR_PAGES.md §3, phase 4).
    #
    #   POST   /api/v1/profiles/:handle/follow      → { following: true,  followers_count }
    #   DELETE /api/v1/profiles/:handle/follow      → { following: false, followers_count }
    #   GET    /api/v1/profile/followers?cursor=    the owner's followers, newest first
    #
    # Public pages only, never your own, and nothing across a block. Unfollowing
    # always works, even once a page has gone private. `followers_count` is
    # null when the page hides how many people follow it.
    class FollowsController < ApplicationController
      include SocialWrites

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :refuse_api_keys, only: %i[create destroy]
      before_action :set_page, only: %i[create destroy]
      before_action -> { throttle!(:follow, per_minute: 30, per_day: 300) }, only: %i[create destroy]

      PAGE = 30

      def create
        return not_found unless @profile.is_public?
        return render json: { error: "That's your own page." }, status: :unprocessable_content if @profile.user_id == current_user.id
        return render json: { error: "You can't follow this page." }, status: :forbidden if Block.between?(current_user, @profile.user)

        Engagement.follow!(current_user, @profile)
        render json: { following: true, followers_count: shown_count }
      end

      def destroy
        Engagement.unfollow!(current_user, @profile)
        render json: { following: false, followers_count: shown_count }
      end

      def followers
        profile = current_user.profile
        return not_found unless profile

        scope = profile.follows.newest_first.includes(follower: :profile)
        after = CursorPaging.decode(params[:cursor])
        scope = scope.where("(follows.created_at, follows.id) < (?, ?)", after[0], after[1]) if after
        rows, cursor = CursorPaging.page(scope.limit(PAGE + 1).to_a, PAGE) { |last| CursorPaging.encode(last.created_at, last.id) }
        render json: { followers: rows.map { |follow| present(follow) }, next_cursor: cursor, count: profile.reload.followers_count }
      end

      private

      def set_page
        @profile = Profile.includes(:user).find_by_handle(params[:handle])
        not_found unless @profile
      end

      def not_found = render(json: { error: "Not found" }, status: :not_found)

      def shown_count
        count = Profile.where(id: @profile.id).pick(:followers_count)
        @profile.show_followers? ? count : nil
      end

      def present(follow)
        user = follow.follower
        profile = user.profile
        {
          id: follow.id,
          name: CommentPresenter.name_of(user),
          handle: profile&.handle,
          avatar_url: user.avatar.present? ? user.avatar.url : nil,
          href: profile&.is_public? && profile.handle.present? ? "/@#{profile.handle}" : nil,
          followed_at: follow.created_at.iso8601
        }
      end
    end
  end
end
