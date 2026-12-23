module Api
  module V1
    class ProfilePhotosController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!, only: :destroy

      # Load the gallery on demand, never in the cacheable page or its metadata.
      def index
        response.headers["Cache-Control"] = "private, no-store"
        profile = Profile.find_by_handle(params[:handle])
        return head :not_found unless profile

        user = profile.user
        owner = user == current_user && params[:preview] != "1"
        return head :not_found unless owner || (profile.is_public? && !Block.between?(user, current_user))

        photos = []
        if user.avatar.present?
          photos << { id: nil, url: user.avatar.url, uploaded_at: user.avatar_uploaded_at&.iso8601 }
        end
        if owner || (photos.any? && profile.show_photo_history?)
          user.profile_photos.order(id: :desc).each do |photo|
            photos << { id: photo.id, url: photo.url, uploaded_at: photo.uploaded_at.iso8601 }
          end
        end
        render json: { photos: photos }
      end

      def destroy
        photo = current_user.profile_photos.find_by(id: params[:id])
        return head :not_found unless photo

        photo.destroy!
        head :no_content
      end
    end
  end
end
