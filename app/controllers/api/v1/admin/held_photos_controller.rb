module Api
  module V1
    module Admin
      # Photos the moderation check held back (CREATOR_PAGES.md §9), for thin.ly
      # staff (admins only). Nobody else sees a held photo; its post can't go
      # out until it's allowed.
      #
      #   GET   /api/v1/admin/held_photos
      #   PATCH /api/v1/admin/held_photos/:id  { decision: "allow" | "remove" }
      class HeldPhotosController < ApplicationController
        skip_before_action :verify_authenticity_token
        before_action :authenticate_user!
        before_action :require_admin

        def index
          photos = MediaAsset.where(status: "held").order(:processed_at, :id).includes(user: :profile).limit(200)
          render json: { photos: photos.map { |photo| present(photo) }, held: MediaAsset.where(status: "held").count }
        end

        def update
          photo = MediaAsset.find_by(id: params[:id], status: "held")
          return render json: { error: "That photo isn't waiting for a review." }, status: :not_found unless photo

          review = { "reviewed_by" => current_user.id, "reviewed_at" => Time.current.iso8601 }
          case params[:decision].to_s
          when "allow"
            photo.with_lock do
              return head :conflict unless photo.held?

              photo.status = "ready"
              photo.move_to!(photo.visibility)
              photo.update!(moderation: photo.moderation.merge(review, "decision" => "allowed"))
            end
          when "remove"
            photo.with_lock do
              return head :conflict unless photo.held?

              photo.update!(status: "failed", error: "This photo can't be posted on thin.ly.",
                            moderation: photo.moderation.merge(review, "decision" => "removed"))
            end
            MediaStorage.backend.delete(*photo.variants.values.filter_map { |variant| variant["key"] })
            photo.update!(variants: {})
          else
            return render json: { error: "Decision must be allow or remove." }, status: :unprocessable_content
          end
          schedule_waiting_post(photo)
          render json: { photo: present(photo) }
        end

        private

        def require_admin
          head :not_found unless current_user.admin?
        end

        # A draft that was waiting for this review to go out at its time
        # (PendingSchedule): scheduled now, or back to its creator with why.
        def schedule_waiting_post(photo)
          PendingSchedule.photo_settled(photo)
        rescue StandardError => e
          Rails.logger.error("[HeldPhotos] scheduling the post for photo #{photo.id}: #{e.class}: #{e.message}")
        end

        def present(photo)
          profile = photo.user.profile
          preview = photo.variants.dig("w640", "key") || photo.variants.dig("w320", "key")
          {
            id: photo.id,
            status: photo.status,
            preview: photo.held? && preview ? MediaStorage.backend.private_url(preview, expires_in: 5.minutes) : nil,
            labels: Array(photo.moderation["labels"]),
            creator: profile && { handle: profile.handle, href: "/@#{profile.handle}" },
            in_post: photo.post_id.present?,
            held_at: photo.processed_at&.iso8601
          }
        end
      end
    end
  end
end
