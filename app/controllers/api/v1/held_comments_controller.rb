module Api
  module V1
    # The comments a creator's hidden words held, waiting for their review
    # (CREATOR_PAGES.md §11, phase 4): newest first, across their posts or for
    # one post, with the words that held each one. Show and Remove are
    # CommentsController's.
    #
    #   GET /api/v1/profile/held_comments?post=<code>&cursor=
    #       → { comments: [comment + held_for + post], next_cursor, count }
    class HeldCommentsController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      def index
        profile = current_user.profile
        return render json: { error: "Not found" }, status: :not_found unless profile

        post = params[:post].present? ? profile.posts.find_by(code: params[:post].to_s) : nil
        return render json: { error: "That post isn't here anymore." }, status: :not_found if params[:post].present? && !post

        page = PostComments.held_on(profile, post: post, cursor: params[:cursor])
        verified = profile.verified_badge?
        render json: {
          comments: page[:comments].map { |comment| CommentPresenter.held_json(comment, creator_id: profile.user_id, viewer: current_user, creator_verified: verified) },
          next_cursor: page[:next_cursor],
          count: post ? post.comments.held.count : PostComments.held_count(profile)
        }
      end
    end
  end
end
