# Shared by the endpoints that like, save, follow and comment (phase 4):
# people only, never API keys, and a rate limit per person.
module SocialWrites
  extend ActiveSupport::Concern

  private

  # API keys are for links and campaigns; following and commenting are for
  # people using thin.ly itself.
  def refuse_api_keys
    return unless current_api_key

    render json: { error: "Follow, like and comment from thin.ly itself, not with an API key." }, status: :forbidden
  end

  # Renders 429 (which stops the action) once this person has done `action`
  # `per_minute` times this minute, or `per_day` times today.
  def throttle!(action, per_minute:, per_day: nil)
    key = "social:#{action}:#{current_user.id}"
    unless RequestThrottle.allow?("#{key}:m", limit: per_minute, period: 60)
      return render json: { error: "You're doing that a lot. Try again in a minute." }, status: :too_many_requests
    end
    return if per_day.nil? || RequestThrottle.allow?("#{key}:d", limit: per_day, period: 1.day.to_i)

    render json: { error: "That's a lot for one day. Try again tomorrow." }, status: :too_many_requests
  end
end
