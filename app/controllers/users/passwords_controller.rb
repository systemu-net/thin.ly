# frozen_string_literal: true

# "Forgot password?" — the link existed on the sign-in page but led nowhere, so
# an email customer who forgot their password was locked out for good.
#
#   POST /users/password  { user: { email } }
#     Always the same answer, whether or not the address has an account, so the
#     form cannot be used to find out who uses thin.ly. Limited per address and
#     per network so it cannot be used to flood someone's inbox.
#
#   PUT /users/password   { user: { reset_password_token, password, password_confirmation } }
#     Sets the new password; the token works once and for six hours.
class Users::PasswordsController < Devise::PasswordsController
  include RackSessionFix
  respond_to :json

  skip_before_action :verify_authenticity_token

  SENT = "If that address has a thin.ly account, a link to set a new password is on its way. It works for 6 hours.".freeze

  def create
    email = params.dig(:user, :email).to_s.strip.downcase
    unless RequestThrottle.allow?("password-reset:ip:#{request.remote_ip}", limit: 10, period: 3600) &&
           RequestThrottle.allow?("password-reset:email:#{Digest::SHA256.hexdigest(email)}", limit: 3, period: 3600)
      return render json: { message: "Too many requests. Wait a little and try again." }, status: :too_many_requests
    end

    User.send_reset_password_instructions(email: email) if email.match?(URI::MailTo::EMAIL_REGEXP)
    render json: { message: SENT }, status: :ok
  end

  def update
    self.resource = resource_class.reset_password_by_token(resource_params)
    if resource.errors.empty?
      resource.unlock_access! if unlockable?(resource)
      # The reset link went to this address, so it's theirs.
      resource.verify_email!
      render json: { message: "Your new password is set. Sign in with it now." }, status: :ok
    else
      render json: { message: reset_error(resource) }, status: :unprocessable_content
    end
  end

  private

  def reset_error(user)
    if user.errors.include?(:reset_password_token)
      "This link has expired or was already used. Ask for a new one."
    else
      user.errors.full_messages.to_sentence
    end
  end
end
