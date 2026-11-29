# Lets any authenticated endpoint accept an API key in place of a browser
# session: `Authorization: Bearer tly_…`.
#
# A valid key signs its owner in for this one request (nothing is written to
# the session), so the existing `authenticate_user!` / `current_user` code in
# every controller works unchanged. A bearer token that is not a thin.ly key is
# left alone for Devise's JWT strategy — and for LevelCode's own tokens — to
# deal with.
module ApiKeyAuthentication
  extend ActiveSupport::Concern

  included do
    # A read-only key is normally held to GET/HEAD. A controller whose protocol
    # is POST-only (MCP) sets this and enforces read-only itself, per operation.
    class_attribute :read_only_keys_checked_per_operation, instance_writer: false, default: false

    before_action :authenticate_with_api_key
  end

  # The key that authenticated this request, or nil for a browser session.
  def current_api_key = @current_api_key

  private

  def authenticate_with_api_key
    token = bearer_token
    return unless ApiKey.token?(token)

    key = ApiKey.authenticate(token)
    return render_api_key_error("That API key is not valid or has been revoked.", :unauthorized) unless key

    if key.read_only? && !request.get? && !request.head? && !read_only_keys_checked_per_operation
      return render_api_key_error("This API key is read-only.", :forbidden)
    end

    key.touch_usage!
    @current_api_key = key
    request.env["warden"].set_user(key.user, scope: :user, store: false)
  end

  def bearer_token
    header = request.headers["Authorization"].to_s
    header.start_with?("Bearer ") ? header.delete_prefix("Bearer ").strip : nil
  end

  def render_api_key_error(message, status)
    response.set_header("WWW-Authenticate", %(Bearer realm="thin.ly API")) if status == :unauthorized
    render json: { error: message }, status: status
  end

  # For the few endpoints that must only be reachable from a signed-in browser
  # (creating and revoking keys): a leaked key must not be able to mint more.
  def require_browser_session!
    return unless current_api_key

    render json: { error: "Manage API keys from your thin.ly account, not with an API key." }, status: :forbidden
  end
end
