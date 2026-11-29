# Serves the conversion-tracking snippet customers put on their own sites.
#
# A controller rather than a file in public/ so it is served identically in
# every environment (production does not rely on Rails' static file server),
# and so the cache lifetime is stated here: short enough that a fix reaches
# customers' sites within the hour, long enough to stay off the request path.
class TrackingController < ApplicationController
  skip_forgery_protection

  SCRIPT_PATH = Rails.root.join("app", "assets", "tracking", "t.js")

  def script
    expires_in 1.hour, public: true
    response.set_header("X-Content-Type-Options", "nosniff")
    response.set_header("Cross-Origin-Resource-Policy", "cross-origin")
    send_data File.read(SCRIPT_PATH), type: "application/javascript; charset=utf-8", disposition: "inline"
  end
end
