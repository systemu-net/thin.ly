module Api
  module V1
    # Liking and saving a post (CREATOR_PAGES.md §1, phase 4).
    #
    #   POST   /api/v1/profiles/:handle/posts/:code/like    → { liked: true,  likes_count }
    #   DELETE /api/v1/profiles/:handle/posts/:code/like    → { liked: false, likes_count }
    #   POST   /api/v1/profiles/:handle/posts/:code/save    → { saved: true }
    #   DELETE /api/v1/profiles/:handle/posts/:code/save    → { saved: false }
    #
    # Signed in; only posts this person can see, and nothing across a block.
    # Taking a like or a save back is always allowed. Each answer carries the
    # state as it now is, so repeating a request is harmless.
    class PostEngagementController < ApplicationController
      include PublicPostLookup
      include SocialWrites

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :refuse_api_keys
      before_action :set_profile, :set_post
      before_action -> { throttle!(:like, per_minute: 60) }, only: %i[like unlike]
      before_action -> { throttle!(:save, per_minute: 60) }, only: %i[save_post unsave_post]
      before_action :check_allowed, only: %i[like save_post]

      def like
        Engagement.like!(@post, current_user)
        render json: { liked: true, likes_count: likes_count }
      end

      def unlike
        Engagement.unlike!(@post, current_user)
        render json: { liked: false, likes_count: likes_count }
      end

      def save_post
        Engagement.save!(@post, current_user)
        render json: { saved: true }
      end

      def unsave_post
        Engagement.unsave!(@post, current_user)
        render json: { saved: false }
      end

      private

      def check_allowed
        problem = engagement.problem
        render json: { error: PostEngagement.message(problem) }, status: :forbidden if problem
      end

      def likes_count = Post.where(id: @post.id).pick(:likes_count)
    end
  end
end
