# The base for LevelCode Cloud's emails: its own sender, reply address and mail
# login (Levelcode::MailSender), never thin.ly's defaults, layout or login. The
# templates are self-contained (LevelCode wordmark, inline styles), so there is
# no layout to wrap them in.
class LevelcodeMailer < ActionMailer::Base
  default from: -> { Levelcode::MailSender.from }, reply_to: -> { Levelcode::MailSender.reply_to }
  layout false

  # LevelCode's own Mailgun login once it is set; until then, today's.
  self.smtp_settings = Levelcode::MailSender.smtp_settings if Levelcode::MailSender.own_login?
end
