# Serves media from the local folder in development and test, where there is
# no CDN (MediaStorage::Local). Private files need the signed `sig` their
# address carries. In production the route isn't even drawn.
class MediaDevController < ApplicationController
  def show
    return head :not_found unless MediaStorage.local?

    key = "media/#{params[:key]}"
    return head :not_found unless MediaStorage.valid_key?(key)
    return head :forbidden unless MediaStorage.backend.readable?(key, params[:sig])

    path = MediaStorage.backend.path_for(key)
    return head :not_found unless path.file?

    response.headers["Cache-Control"] = "private, no-store" if key.start_with?("media/private/")
    return send_file path, type: "image/webp", disposition: "inline" unless key.end_with?(".mp4")

    # Stream byte ranges for seeking, rooted at the same store that checked the signature.
    files = Rack::Files.new(MediaStorage.backend.root)
    status, headers, body = files.call(request.env.merge("PATH_INFO" => "/#{key}"))
    response.headers["Accept-Ranges"] = "bytes"
    # The route is final: do not let Rack's fallback header turn a 416 into a 404.
    response.headers.merge!(headers.except("x-cascade"))
    self.status = status
    self.response_body = body
  end
end
