# Serves photos from the local folder in development and test, where there is
# no CDN (MediaStorage::Local). Private photos need the signed `sig` their
# address carries. In production the route isn't even drawn.
class MediaDevController < ApplicationController
  def show
    return head :not_found unless MediaStorage.local?

    key = "media/#{params[:key]}"
    return head :not_found unless MediaStorage.valid_key?(key)
    return head :forbidden unless MediaStorage.backend.readable?(key, params[:sig])

    path = MediaStorage.backend.path_for(key)
    return head :not_found unless path.file?

    send_file path, type: "image/webp", disposition: "inline"
  end
end
