# A report that may involve a child, self-harm or violence reaches the admins
# at once, not when someone next opens the queue (CREATOR_PAGES.md §11).
# A child-safety report starts the NCMEC reporting runbook.
class ReportMailer < ApplicationMailer
  def urgent
    @report = Report.find(params[:report_id])
    @subject_label = ReportsPresenter.subject_label(@report)
    @origin = SalesMessages.app_origin
    admins = User.where(role: "admin").pluck(:email)
    return if admins.empty?

    mail to: admins, subject: "[Urgent report] #{@report.reason.tr('_', ' ')} — #{@subject_label}"
  end
end
