module Api
  module V1
    # Comments and replies on a post (CREATOR_PAGES.md §1, phase 4).
    #
    #   GET  /api/v1/profiles/:handle/posts/:code/comments?cursor=              top comments, newest first
    #   GET  /api/v1/profiles/:handle/posts/:code/comments/:id                  one thread, for a link from a notice
    #   GET  /api/v1/profiles/:handle/posts/:code/comments/:id/replies?cursor=  its replies, oldest first
    #   POST /api/v1/profiles/:handle/posts/:code/comments { body, reply_to_id? }
    #
    # Reading needs no account, only a post this visitor can see; the comments
    # of a locked members-only post stay with its members. Writing follows
    # PostEngagement#comment_rule. Deleting is CommentsController.
    class PostCommentsController < ApplicationController
      include PublicPostLookup
      include SocialWrites

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!, only: :create
      before_action :refuse_api_keys, only: :create
      before_action :set_profile, :set_post
      before_action :require_visible
      before_action -> { throttle!(:comment, per_minute: 8, per_day: 200) }, only: :create

      # The creator also gets how many are waiting for their review here.
      def index
        page = PostComments.page(@post, viewer: current_user, cursor: params[:cursor])
        render json: {
          comments: page[:comments].map { |comment| present(comment) },
          next_cursor: page[:next_cursor],
          count: count_for_viewer,
          rule: engagement.comment_rule,
          held_count: engagement.owner? ? @post.comments.held.count : nil
        }
      end

      def show
        comment = PostComments.visible_for(@post.comments, current_user).includes(:parent).find_by(id: params[:id])
        top = comment&.parent || comment
        return not_here unless top && PostComments.visible_for(@post.comments, current_user).exists?(id: top.id)

        page = PostComments.replies(top, viewer: current_user)
        render json: {
          comment: present(top),
          replies: page[:comments].map { |reply| present(reply) },
          next_cursor: page[:next_cursor],
          rule: engagement.comment_rule
        }
      end

      def replies
        top = PostComments.visible_for(@post.comments.top_level, current_user).find_by(id: params[:id])
        return not_here unless top

        page = PostComments.replies(top, viewer: current_user, cursor: params[:cursor])
        render json: { replies: page[:comments].map { |reply| present(reply) }, next_cursor: page[:next_cursor] }
      end

      def create
        rule = engagement.comment_rule
        unless rule == "open"
          return render json: { error: PostEngagement.message(rule), rule: rule }, status: (rule == "off" ? :unprocessable_content : :forbidden)
        end

        reply_to = nil
        if params[:reply_to_id].present?
          # Only a comment everyone can see can be answered (not a held one).
          reply_to = PostComments.visible_for(@post.comments, current_user).visible.includes(:parent, :user).find_by(id: params[:reply_to_id])
          return not_here unless reply_to
        end

        comment = PostComments.create!(@post, user: current_user, body: params[:body], reply_to: reply_to)
        render json: { comment: present(comment), comments_count: count_for_viewer }, status: :created
      rescue PostComments::Refused => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      private

      def require_visible
        render json: { error: PostEngagement.message("locked") }, status: :forbidden unless engagement.visible?
      end

      def not_here = render(json: { error: "That comment isn't here anymore." }, status: :not_found)

      # Shown comments, plus this viewer's own held ones: their count looks as
      # if it went through, like the comment itself.
      def count_for_viewer
        count = Post.where(id: @post.id).pick(:comments_count).to_i
        current_user ? count + @post.comments.held.where(user_id: current_user.id).count : count
      end

      def present(comment)
        @creator_verified = @profile.verified_badge? if @creator_verified.nil?
        CommentPresenter.json(comment, creator_id: @profile.user_id, viewer: current_user, creator_verified: @creator_verified)
      end
    end
  end
end
