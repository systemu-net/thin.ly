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
          reports = Report.where(status: status)
                          .order(created_at: status == "open" ? :asc : :desc)
                          .includes(:subject, :reporter, :resolved_by)
                          .limit(200).to_a
          # A polymorphic include can't reach further: reported comments'
          # writers and posts, in two more queries.
          comments = reports.map(&:subject).grep(Comment)
          ActiveRecord::Associations::Preloader.new(records: comments, associations: [ { user: :profile }, { post: :profile } ]).call
          render json: {
            reports: reports.map { |report| ReportsPresenter.json(report, open_counts) },
            open: Report.unresolved.count
          }
        end

        def update
          report = Report.find_by(id: params[:id])
          return render json: { error: "Report not found" }, status: :not_found unless report

          status = params[:status].to_s
          return render json: { error: "Status must be open, actioned or dismissed." }, status: :unprocessable_content unless Report::STATUSES.include?(status)

          Report.transaction do
            if ActiveModel::Type::Boolean.new.cast(params[:make_page_private]) && report.subject.is_a?(Profile)
              profile = report.subject
              profile.update!(privacy: profile.privacy.to_h.merge("is_public" => false))
            end
            # Phase 4: acting on a reported comment takes it down for everyone.
            PostComments.remove!(report.subject, by: current_user) if status == "actioned" && report.subject.is_a?(Comment)
            report.resolve!(by: current_user, status: status, note: params[:note])
          end
          render json: { report: ReportsPresenter.json(report.reload, open_counts) }
        end

        private

        def require_admin
          head :not_found unless current_user.admin?
        end

        def open_counts
          @open_counts ||= Report.unresolved.group(:subject_type, :subject_id).count
        end
      end
    end
  end
end
