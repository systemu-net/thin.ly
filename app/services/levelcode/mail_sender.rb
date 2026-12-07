# frozen_string_literal: true

module Levelcode
  # Who LevelCode Cloud's emails come from, and through which mail login.
  #
  # LevelCode sends through a Mailgun domain of its own (levelcode.ai) with an
  # SMTP login of its own, so nothing it sends is signed for thin.ly, and thin.ly's
  # emails never carry LevelCode's name. Until that login is set
  # (LEVELCODE_SMTP_USER_NAME and LEVELCODE_SMTP_PASSWORD), LevelCode keeps
  # today's sender on thin.ly's login, so sign-in codes never stop arriving.
  # LEVELCODE_MAIL_FROM still overrides the sender, as it always has.
  module MailSender
    FROM = "LevelCode <notifications@levelcode.ai>"
    REPLY_TO = "LevelCode <support@levelcode.ai>"
    INTERIM_FROM = "LevelCode <notifications@thin.ly>"

    module_function

    def own_login?
      ENV["LEVELCODE_SMTP_USER_NAME"].present? && ENV["LEVELCODE_SMTP_PASSWORD"].present?
    end

    def from
      ENV["LEVELCODE_MAIL_FROM"].presence || (own_login? ? FROM : INTERIM_FROM)
    end

    def reply_to
      ENV["LEVELCODE_MAIL_REPLY_TO"].presence || (own_login? ? REPLY_TO : nil)
    end

    def smtp_settings
      {
        address: ENV.fetch("LEVELCODE_SMTP_ADDRESS", "smtp.mailgun.org"),
        port: 587,
        domain: ENV.fetch("LEVELCODE_SMTP_DOMAIN", "levelcode.ai"),
        user_name: ENV["LEVELCODE_SMTP_USER_NAME"],
        password: ENV["LEVELCODE_SMTP_PASSWORD"],
        authentication: :plain,
        enable_starttls_auto: true
      }
    end

    # Per-message delivery options for a mailer that isn't LevelcodeMailer but
    # sends one of LevelCode's emails (the signup notice).
    def delivery_options
      own_login? ? smtp_settings : nil
    end

    # Links in LevelCode's emails go to LevelCode's own site (Levelcode::Hosts):
    # levelcode.ai in production, its own tunnel in development.
    def origin
      Hosts.current.origin
    end
  end
end
