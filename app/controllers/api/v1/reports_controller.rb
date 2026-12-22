module Api
  module V1
    # "Report this page" and, from phase 4, "Report" on a comment
    # (CREATOR_PAGES.md §11). Signed in or not: someone who sees something
    # harmful shouldn't have to make an account to say so.
    #
    #   POST /api/v1/reports { handle, reason, details? }
    #   POST /api/v1/reports { handle, post_code, reason, details? }
    #   POST /api/v1/reports { comment_id, reason, details? }
    class ReportsController < ApplicationController
      skip_before_action :verify_authenticity_token

      def create
        unless RequestThrottle.allow?("reports:#{request.remote_ip}", limit: 10, period: 1.hour.to_i)
          return render json: { error: "That's a lot of reports from here. Try again later." }, status: :too_many_requests
        end

        subject, problem, status =
          if params.key?(:comment_id) then find_comment
          elsif params.key?(:post_code) then find_post
          else find_page
          end
        return render json: { error: problem }, status: status if problem

        report = Report.new(
          reporter: current_user, subject: subject,
          reason: params[:reason].to_s, details: params[:details].to_s.strip.presence,
          reporter_fingerprint: Report.fingerprint(request.remote_ip)
        )
        if report.save
          render json: { ok: true }, status: :created
        else
          render json: { errors: report.errors.full_messages }, status: :unprocessable_content
        end
      end

      private

      def find_post
        page = Profile.find_by_handle(params[:handle])
        post = PublicPosts.find(page, params[:post_code]) if PublicPosts.visible_to?(page, current_user)
        return [ nil, "Post not found.", :not_found ] unless post && PostAccess.new(page, current_user).can_see?(post)
        return [ nil, "That's your own post.", :unprocessable_content ] if post.user_id == current_user&.id

        [ post, nil, nil ]
      end

      # => [ subject, problem, status ]
      def find_page
        subject = Profile.find_by_handle(params[:handle])
        return [ nil, "That page doesn't exist.", :not_found ] unless subject
        return [ nil, "That's your own page.", :unprocessable_content ] if current_user && subject.user_id == current_user.id

        [ subject, nil, nil ]
      end

      # Only a comment this person can see.
      def find_comment
        comment = PostComments.find_seen(params[:comment_id], current_user)
        return [ nil, "That comment isn't here anymore.", :not_found ] unless comment
        return [ nil, "That's your own comment.", :unprocessable_content ] if current_user && comment.user_id == current_user.id

        [ comment, nil, nil ]
      end
    end
  end
end
