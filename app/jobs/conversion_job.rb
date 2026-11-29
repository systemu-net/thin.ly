require "sidekiq"

# Records a conversion whose click has not been written yet.
#
# Clicks are persisted asynchronously (ClickJob), so a destination that reports
# a conversion the instant it loads can beat its own click into the database.
# The beacon endpoint tries synchronously first; when the click id is not there
# yet it hands over to this job, which looks again a few times and then gives
# up quietly — an unknown click id is far more often a typo or a probe than a
# race.
class ConversionJob
  include Sidekiq::Job

  sidekiq_options queue: "default", retry: false

  MAX_ATTEMPTS = 4
  RETRY_IN = 20 # seconds

  def perform(click_uid, attributes, attempt = 1)
    click = Click.find_by(uid: click_uid)

    if click
      Conversion.record_for_click!(click, **attributes.symbolize_keys)
    elsif attempt < MAX_ATTEMPTS
      self.class.perform_in(RETRY_IN, click_uid, attributes, attempt + 1)
    end
  end
end
