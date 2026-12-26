module Api
  module V1
    # POST /like accepts an optional reaction from PostLike::REACTIONS.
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
        if params.key?(:reaction) && !PostLike::REACTIONS.include?(params[:reaction])
          return render json: { error: "Choose a supported reaction." }, status: :unprocessable_content
        end

        Engagement.like!(@post, current_user, reaction: params[:reaction])
        render_reactions
      end

      def unlike
        Engagement.unlike!(@post, current_user)
        unless access.can_see?(@post)
          return render json: { liked: false, likes_count: @post.reload.likes_count, reaction: nil }
        end

        render_reactions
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

      def render_reactions
        counts = Engagement.reaction_counts_for([ @post ]).fetch(@post.id, {})
        reaction = Engagement.reactions_for([ @post ], current_user)[@post.id]
        render json: { liked: reaction.present?, likes_count: counts.values.sum, reaction: reaction, reaction_counts: counts }
      end
    end
  end
end
