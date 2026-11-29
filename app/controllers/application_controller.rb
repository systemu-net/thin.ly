class ApplicationController < ActionController::Base
  include Pagy::Backend
  include ApiKeyAuthentication
  include AccessTracking

  # Every signed-in request marks the customer as seen (at most once per 15
  # minutes, see AccessTracking#touch_access!). Until now only LevelCode wrote
  # last_seen_at, so nothing could tell an active thin.ly customer from one who
  # had quietly stopped coming back — the first warning sign of a cancellation.
  def authenticate_user!(opts = {})
    user = super
    touch_access!(user)
    user
  end

  # Use null_session instead of exception for API compatibility
  # This allows API endpoints to skip CSRF without raising exceptions
  protect_from_forgery with: :null_session
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  # allow_browser versions: :modern

  # The signed-in user's profile (every user has one; built defensively).
  def current_profile
    return nil unless current_user

    current_user.profile || current_user.create_default_profile
  end

  def log_api_request(logable)
    current_user.plan.api_requests.create(logable: logable)
  end

  LIMITED_RESOURCES = { "links" => "Link", "qr_codes" => "QrCode", "brand_pages" => "BrandPage" }.freeze

  # A plan limit, said plainly: what was used up, when it frees up, and the
  # plan that covers it (PlanFit). `upgrade: true` lets the app show the offer.
  def check_api_limit
    plan = current_user.plan
    return unless plan.send("#{controller_name}_limit_exceeded?".to_sym)

    logable = LIMITED_RESOURCES.fetch(controller_name)
    render json: PlanFit.limit_reached(
      current_user, controller_name,
      used: plan.send("#{controller_name}_created_within_last_30_days"),
      allowed: plan.send(controller_name),
      frees_up_at: PlanFit.frees_up_at(plan, logable)
    ), status: :too_many_requests
  end
end
