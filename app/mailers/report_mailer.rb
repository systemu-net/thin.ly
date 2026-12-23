# A report that may involve a child, self-harm or violence reaches the admins
# at once, not when someone next opens the queue (CREATOR_PAGES.md §11).
# A child-safety report starts the NCMEC reporting runbook.
class ReportMailer < ApplicationMailer
  def urgent
    @report = Report.find(params[:report_id])
    return safety_alert("report", @report.id) if @report.reason == "child_safety"

    @subject_label = ReportsPresenter.subject_label(@report)
    @origin = SalesMessages.app_origin
    admins = User.where(role: "admin").pluck(:email)
    return if admins.empty?

    mail to: admins, subject: "[Urgent report] #{@report.reason.tr('_', ' ')} — #{@subject_label}"
  end

  def media_alert
    safety_alert("media case", params.fetch(:case_id))
  end

  private

  def safety_alert(kind, id)
    recipient = ChildSafety.contact
    if recipient.blank?
      if kind == "media case" || ChildSafety.founder_pilot?
        raise ChildSafety::Unavailable, "Safety paging contact unavailable"
      end

      # Before onboarding, keep the existing emergency notification, ID only.
      recipient = User.where(role: "admin").pluck(:email)
      return if recipient.empty?
    end
    mail to: recipient, reply_to: recipient, subject: "[Urgent report] child safety: #{kind} ##{id}",
      content_type: "text/plain",
      body: "Escalate #{kind} ##{id} to the trained responder now. Follow the child-safety runbook for preservation and NCMEC reporting. Do not download, forward or reply with content."
  end
end
