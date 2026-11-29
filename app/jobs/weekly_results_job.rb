# Mondays: "Your week on thin.ly" to every customer who has something to read
# about (WeeklyResults leaves out the 10% holdout and quiet accounts it wrote
# to in the last four weeks). Safe to run twice: an account is written to at
# most once every six days.
class WeeklyResultsJob
  include Sidekiq::Job

  sidekiq_options queue: :mailers, retry: 1

  def perform
    sent = WeeklyResults.send_all!
    Rails.logger.info("[WeeklyResults] queued #{sent.size} emails")
  end
end
