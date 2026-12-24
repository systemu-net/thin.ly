module Api
  module V1
    module Admin
      # The reports queue for thin.ly staff (admins only). Oldest open report
      # first; urgent ones are also emailed the moment they arrive.
      #
      #   GET   /api/v1/admin/reports?status=open|actioned|dismissed
      #   PATCH /api/v1/admin/reports/:id { status, note?, make_page_private? }
      class ReportsController < ApplicationController
        skip_before_action :verify_authenticity_token
        before_action :authenticate_user!
        before_action :require_admin

        def index
          status = Report::STATUSES.include?(params[:status]) ? params[:status] : "open"
          reports = visible_reports.where(status: status)
                          .order(created_at: status == "open" ? :asc : :desc)
                          .includes(:subject, :reporter, :resolved_by)
                          .limit(200).to_a
          # A polymorphic include can't reach further: reported comments'
          # writers and posts, in two more queries.
          comments = reports.map(&:subject).grep(Comment)
          ActiveRecord::Associations::Preloader.new(records: comments, associations: [ { user: :profile }, { post: :profile } ]).call
          posts = reports.map(&:subject).grep(Post)
          ActiveRecord::Associations::Preloader.new(records: posts, associations: :profile).call
          render json: {
            reports: reports.map { |report| ReportsPresenter.json(report, open_counts) },
            open: visible_reports.unresolved.count
          }
        end

        def update
          report = visible_reports.find_by(id: params[:id])
          return render json: { error: "Report not found" }, status: :not_found unless report

          status = params[:status].to_s
          return render json: { error: "Status must be open, actioned or dismissed." }, status: :unprocessable_content unless Report::STATUSES.include?(status)

          Report.transaction do |transaction|
            report.lock!
            if ActiveModel::Type::Boolean.new.cast(params[:make_page_private]) && report.subject.is_a?(Profile)
              profile = report.subject
              profile.update!(privacy: profile.privacy.to_h.merge("is_public" => false))
            end
            # Phase 4: acting on a reported comment takes it down for everyone.
            PostComments.remove!(report.subject, by: current_user) if status == "actioned" && report.subject.is_a?(Comment)
            if status == "actioned" && report.subject.is_a?(Post)
              post = report.subject
              post.lock!
              post.archive! if post.published?
              # Storage changes can't roll back with the report. Reapplying an
              # action also retries placement for an already archived video.
              if post.archived?
                transaction.after_commit do
                  post.photos.where(kind: "video").each { |clip| clip.move_to!("private") }
                end
              end
            end
            report.resolve!(by: current_user, status: status, note: params[:note])
          end
          render json: { report: ReportsPresenter.json(report.reload, open_counts) }
        end

        private

        def require_admin
          no_store
          return head :not_found unless current_user.admin?

          head :not_found if ChildSafety.creator_launch? && (current_api_key || !ChildSafety.launch_reviewer?(current_user))
        end

        def visible_reports
          reports = Report.independent_of(current_user)
          return reports if ChildSafety.responder_ids.include?(current_user.id)

          reports.where.not(reason: "child_safety")
        end

        def open_counts
          @open_counts ||= visible_reports.unresolved.group(:subject_type, :subject_id).count
        end
      end
    end
  end
end
