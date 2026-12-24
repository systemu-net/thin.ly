# A report that may involve a child, self-harm or violence reaches the admins
# at once, not when someone next opens the queue (CREATOR_PAGES.md §11).
# A child-safety report starts the NCMEC reporting runbook.
class ReportMailer < ApplicationMailer
  def urgent
    @report = Report.find(params[:report_id])
    return safety_alert("report", @report.id, @report.subject_user_id) if @report.reason == "child_safety"
    raise ChildSafety::Unavailable, "Unknown report subject" unless @report.subject_user_id
    return launch_alert if ChildSafety.creator_launch?
    return unless @report.urgent?

    @subject_label = ReportsPresenter.subject_label(@report)
    @origin = SalesMessages.app_origin
    admins = User.where(role: "admin").where.not(id: @report.subject_user_id).pluck(:email)
    return if admins.empty?

    mail to: admins, subject: "[Urgent report] #{@report.reason.tr('_', ' ')} — #{@subject_label}"
  end

  def media_alert
    incident = MediaSafetyCase.find(params.fetch(:case_id))
    safety_alert("media case", incident.id, incident.user_id)
  end

  private

  def launch_alert
    conflict = ChildSafety.launch_conflict?(@report.subject_user_id)
    return unless conflict || @report.urgent?

    recipient = ChildSafety.contact_for(@report.subject_user_id)
    raise ChildSafety::Unavailable, "Safety paging contact unavailable" if recipient.blank?

    channel = conflict ? "independent escalation process" : "restricted report queue"
    mail to: recipient, reply_to: recipient, subject: "[Review required] report ##{@report.id}",
      content_type: "text/plain", body: "Triage report ##{@report.id} now through the #{channel}."
  end

  def safety_alert(kind, id, subject_id)
    recipient = ChildSafety.contact_for(subject_id)
    if recipient.blank?
      if kind == "media case" || ChildSafety.pilot_mode || ENV["CHILD_SAFETY_ADMIN_IDS"].present?
        raise ChildSafety::Unavailable, "Safety paging contact unavailable"
      end

      # Before onboarding, keep the existing emergency notification, ID only.
      recipient = User.where(role: "admin").where.not(id: subject_id).pluck(:email)
      return if recipient.empty?
    end
    mail to: recipient, reply_to: recipient, subject: "[Urgent report] child safety: #{kind} ##{id}",
      content_type: "text/plain",
      body: "Escalate #{kind} ##{id} to the trained responder now. Follow the child-safety runbook for preservation and NCMEC reporting. Do not download, forward or reply with content."
  end
end
