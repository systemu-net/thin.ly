module Api
  module V1
    # Blocking (CREATOR_PAGES.md §11). A creator blocks someone who supported
    # them while signed in; anyone blocks a page by its handle, or (phase 4)
    # whoever wrote a comment they can see. A block also undoes follows, likes
    # and comments between the two (SocialCleanup).
    #
    #   GET    /api/v1/blocks
    #   POST   /api/v1/blocks { support_id } or { handle } or { comment_id }
    #   DELETE /api/v1/blocks/:id
    class BlocksController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      def index
        blocks = current_user.blocks_made.includes(blocked: :profile).order(created_at: :desc)
        render json: { blocks: blocks.map { |block| present(block) } }
      end

      def create
        target, problem = find_target
        return render json: { error: problem }, status: (problem == NOT_FOUND ? :not_found : :unprocessable_content) if problem

        block = current_user.blocks_made.find_or_create_by!(blocked: target)
        render json: { block: present(block) }, status: :created
      rescue ActiveRecord::RecordNotUnique
        render json: { block: present(current_user.blocks_made.find_by!(blocked: target)) }, status: :created
      end

      def destroy
        current_user.blocks_made.find_by(id: params[:id])&.destroy!
        head :no_content
      end

      private

      NOT_FOUND = "We couldn't find who to block.".freeze

      # => [ user, nil ] or [ nil, what's wrong ]
      def find_target
        if params[:support_id].present?
          support = current_user.supports.find_by(id: params[:support_id])
          return [ nil, NOT_FOUND ] unless support
          return [ nil, "They supported you without an account. Hide their message instead." ] unless support.supporter_user

          target = support.supporter_user
        elsif params[:comment_id].present?
          comment = PostComments.find_seen(params[:comment_id], current_user)
          return [ nil, NOT_FOUND ] unless comment

          target = comment.user
        else
          target = Profile.find_by_handle(params[:handle])&.user
          return [ nil, NOT_FOUND ] unless target
        end
        return [ nil, "You can't block yourself." ] if target.id == current_user.id

        [ target, nil ]
      end

      def present(block)
        profile = block.blocked.profile
        {
          id: block.id,
          user_id: block.blocked_id,
          handle: profile&.handle,
          name: profile&.display_name.presence || profile&.handle,
          created_at: block.created_at.iso8601
        }
      end
    end
  end
end
