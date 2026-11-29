# Preview "Your week on thin.ly" at /rails/mailers/weekly_results_mailer
# (built from the first account with links; nothing is saved or sent).
class WeeklyResultsMailerPreview < ActionMailer::Preview
  def weekly
    user = User.where(id: Link.select(:user_id)).order(:id).first || User.first
    WeeklyResultsMailer.with(user: user, report: WeeklyResults.report_for(user)).weekly
  end

  def quiet_week
    user = User.first
    report = WeeklyResults.report_for(user).merge(clicks: 0, clicks_before: 0, supporters: 0, campaign: nil, quiet: true)
    WeeklyResultsMailer.with(user: user, report: report).weekly
  end
end
