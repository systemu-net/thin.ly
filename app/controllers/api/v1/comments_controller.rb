module Api
  module V1
    # Taking a comment down, and showing a held one (CREATOR_PAGES.md §1, §11,
    # phase 4).
    #
    #   DELETE /api/v1/comments/:id           → { comments_count }
    #   POST   /api/v1/comments/:id/approve   → { comment, comments_count }   "Show", on a held comment
    #
    # Its writer deletes a comment, replies and all; the post's creator removes
    # it (hidden from everyone, kept for the reports queue). Only the creator
    # shows a comment their hidden words held. For anyone else it isn't there:
    # systemu.net let anyone delete anyone's comment by id.
    class CommentsController < ApplicationController
      include SocialWrites

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :refuse_api_keys

      def destroy
        comment = Comment.standing.includes(post: :profile).find_by(id: params[:id])
        if comment&.user_id == current_user.id
          PostComments.delete!(comment)
        elsif comment && comment.post.profile.user_id == current_user.id
          PostComments.remove!(comment, by: current_user)
        else
          return not_here
        end
        render json: { comments_count: Post.where(id: comment.post_id).pick(:comments_count) }
      end

      def approve
        comment = Comment.held.includes(:parent, user: :profile, post: { profile: :user }).find_by(id: params[:id])
        return not_here unless comment && comment.post.profile.user_id == current_user.id

        PostComments.approve!(comment)
        profile = comment.post.profile
        render json: {
          comment: CommentPresenter.json(comment, creator_id: profile.user_id, viewer: current_user, creator_verified: profile.verified_badge?),
          comments_count: Post.where(id: comment.post_id).pick(:comments_count)
        }
      rescue PostComments::Refused => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      private

      def not_here = render(json: { error: "That comment isn't here anymore." }, status: :not_found)
    end
  end
end
