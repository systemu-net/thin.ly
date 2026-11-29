# "Your week on thin.ly": a customer's own results and one next step. Comes
# with a one-click unsubscribe (RFC 8058 List-Unsubscribe headers and a link in
# the footer) that works without signing in.
class WeeklyResultsMailer < ApplicationMailer
  helper_method :money, :count

  def weekly
    @user = params[:user]
    @report = params[:report]
    @name = @user.profile&.display_name.presence || "there"
    @unsubscribe_url = "#{SalesMessages.app_origin}/email/unsubscribe/#{WeeklyResults.unsubscribe_token(@user)}"
    @postal_address = ENV["MAIL_POSTAL_ADDRESS"].presence

    headers["List-Unsubscribe"] = "<#{@unsubscribe_url}>"
    headers["List-Unsubscribe-Post"] = "List-Unsubscribe=One-Click"

    mail to: @user.email, subject: subject_for(@report)
  end

  private

  def subject_for(report)
    if report[:clicks].positive?
      change = report[:change_percent]
      trend = change.nil? || change.zero? ? "" : " (#{change.positive? ? "+" : "−"}#{change.abs}%)"
      "Your week on thin.ly: #{count(report[:clicks])} #{"click".pluralize(report[:clicks])}#{trend}"
    elsif report[:supporters].positive?
      "Your week on thin.ly: #{report[:supporters]} new #{"supporter".pluralize(report[:supporters])}"
    else
      "Your thin.ly links are ready when you are"
    end
  end

  def money(cents)
    dollars = cents.to_i / 100.0
    dollars == dollars.round ? "$#{count(dollars.round)}" : format("$%.2f", dollars)
  end

  def count(number)
    ActiveSupport::NumberHelper.number_to_delimited(number)
  end
end
