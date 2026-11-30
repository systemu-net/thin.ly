# thin.ly's emails: its own name on the sender, and replies to support.
# LevelCode Cloud's emails have their own base (LevelcodeMailer).
class ApplicationMailer < ActionMailer::Base
  FROM = "thin.ly <notifications@thin.ly>".freeze
  REPLY_TO = "thin.ly <support@thin.ly>".freeze

  default from: FROM, reply_to: REPLY_TO
  layout "mailer"
end
