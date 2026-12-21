# frozen_string_literal: true

# LevelCode Cloud passwordless sign-in email (Levelcode::EmailCode). Its sender,
# reply address and mail login are LevelCode's own (LevelcodeMailer).
class LevelcodeAuthMailer < LevelcodeMailer
  def login_code(email, code)
    @code = code
    @ttl_minutes = (Levelcode::EmailCode::TTL / 60).to_i
    mail(to: email, subject: "#{code} is your LevelCode sign-in code")
  end
end
