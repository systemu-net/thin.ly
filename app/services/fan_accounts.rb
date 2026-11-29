# Fan accounts (CREATOR_PAGES.md, phase 1): the account a used sign-in link
# opens, and how an account is described to the app.
module FanAccounts
  module_function

  # The account with that email, or a new fan account. A new one needs the
  # Terms accepted when the code was asked for.
  def for_link!(link)
    user = link.user || User.find_by(email: link.email) || create_fan!(link)
    link.update_columns(user_id: user.id) if link.user_id != user.id
    # The link or code went to this address, so it's theirs.
    user.verify_email!(link.email)
  end

  def create_fan!(link)
    user = User.create!(
      email: link.email,
      password: Devise.friendly_token[0, 20],
      terms_accepted: link.terms_accepted,
      onboarding: "fan",
      signup_name: link.name
    )
    SignupAttribution.stamp!(user, link.attribution) if link.attribution.present?
    user
  rescue ActiveRecord::RecordNotUnique
    # Two links for the same new address used at once: the other one won.
    User.find_by!(email: link.email)
  rescue ActiveRecord::RecordInvalid => e
    # The same race, caught a step earlier: the other signup committed between
    # the lookup above and this one's validation, so Devise reports the email
    # as taken. That account is the one the link opens. Any other invalid
    # field is a real error.
    raise unless email_taken_only?(e.record)

    User.find_by!(email: link.email)
  end

  def email_taken_only?(record)
    errors = record.errors
    errors.of_kind?(:email, :taken) && errors.attribute_names == [ :email ] && errors.where(:email).all? { |error| error.type == :taken }
  end

  # Gives the user the long-lived token a fan's cookie carries (the same six
  # months as "remember me"). Fans don't come back to type a code every day.
  def issue_token!(controller, user)
    token, _payload = Warden::JWTAuth::UserEncoder.new.call(user, :user, nil)
    controller.response.set_header("Authorization", "Bearer #{token}")
    controller.request.env[JwtRememberMe::ENV_FLAG] = true
  end

  def user_json(user)
    {
      id: user.id,
      email: user.email,
      onboarding: user.onboarding,
      name: user.profile&.display_name,
      handle: user.profile&.handle,
      avatar_url: user.avatar.present? ? user.avatar.url : nil
    }
  end
end
