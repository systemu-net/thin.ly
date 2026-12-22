# How a report reads in the admin queue and in the urgent email.
module ReportsPresenter
  module_function

  def subject_label(report)
    return "#{report.subject_type} ##{report.subject_id} (restricted report ##{report.id})" if report.reason == "child_safety"

    subject = report.subject
    case subject
    when Profile then "@#{subject.handle}#{" (#{subject.display_name})" if subject.display_name.present?}"
    when Post then "Post ##{subject.id} by @#{subject.profile.handle}"
    # Phase 4: who wrote it, where, and what it says.
    when Comment
      writer = subject.user.profile&.handle
      state = { "held" => " (held by hidden words)", "removed" => " (removed)" }.fetch(subject.status, "")
      "Comment by #{writer ? "@#{writer}" : 'someone'} on @#{subject.post.profile.handle}'s post#{state}: “#{subject.excerpt(140)}”"
    when nil then "#{report.subject_type} ##{report.subject_id} (deleted)"
    else "#{report.subject_type} ##{report.subject_id}"
    end
  end

  def href(subject)
    case subject
    when Profile then "/@#{subject.handle}"
    when Post then subject.page_path
    when Comment then "/@#{subject.post.profile.handle}/p/#{subject.post.code}?comment=#{subject.id}"
    end
  end

  def public?(subject)
    case subject
    when Profile then subject.is_public?
    when Post then subject.published?
    when Comment then subject.visible?
    end
  end

  def json(report, open_counts = {})
    subject = report.subject
    {
      id: report.id,
      reason: report.reason,
      urgent: report.urgent?,
      details: report.details,
      status: report.status,
      created_at: report.created_at.iso8601,
      subject: {
        type: report.subject_type,
        id: report.subject_id,
        label: subject_label(report),
        href: report.reason == "child_safety" ? nil : href(subject),
        public: public?(subject),
        # A comment's own state: visible, held (by hidden words) or removed.
        state: subject.is_a?(Comment) ? subject.status : nil
      },
      reporter: report.reporter&.email,
      open_reports_on_subject: open_counts[[ report.subject_type, report.subject_id ]].to_i,
      resolved_by: report.resolved_by&.email,
      resolved_at: report.resolved_at&.iso8601,
      resolution_note: report.resolution_note
    }
  end
end
