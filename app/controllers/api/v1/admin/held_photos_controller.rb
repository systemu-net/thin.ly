module Api
  module V1
    module Admin
      # Photos the moderation check held back (CREATOR_PAGES.md §9), for thin.ly
      # staff (admins only). Nobody else sees a held photo; its post can't go
      # out until it's allowed.
      #
      #   GET   /api/v1/admin/held_photos
      #   GET   /api/v1/admin/held_photos/:id
      #   PATCH /api/v1/admin/held_photos/:id  { decision: "allow" | "remove" | "escalate" }
      class HeldPhotosController < ApplicationController
        skip_before_action :verify_authenticity_token
        before_action :authenticate_user!
        before_action :require_admin
        before_action :load_photo, only: %i[show update]

        def index
          queue = MediaAsset.reviewable_by(current_user)
          photos = queue.order(:processed_at, :id).includes(user: :profile).limit(200)
          render json: { photos: photos.map { |photo| present(photo) }, held: queue.count }
        end

        def show
          data = present(@photo, reveal: true)
          if (@photo.pilot? || @photo.video?) && data[:preview]
            data[:review_token] = @photo.signed_id(purpose: review_purpose, expires_in: 5.minutes)
            Rails.logger.info("[HeldPhotos] reviewer=#{current_user.id} preview=#{@photo.id}")
          end
          render json: { photo: data }
        end

        def update
          photo = @photo
          decision = params[:decision].to_s
          unless %w[allow remove].include?(decision) || (decision == "escalate" && photo.pilot?)
            return render json: { error: "Invalid photo decision." }, status: :unprocessable_content
          end
          if (photo.pilot? || photo.video?) && decision == "allow" &&
              MediaAsset.find_signed(params[:review_token].to_s, purpose: review_purpose) != photo
            return render json: { error: "Open the photo again before approving it." }, status: :conflict
          end
          unless photo.review!(decision, reviewer: current_user)
            return render json: { error: "Review unavailable. Check creator access and the upload settings." }, status: :conflict
          end
          MediaProcessJob.perform_later(photo.id) if decision == "escalate"
          schedule_waiting_post(photo)
          render json: { photo: present(photo) }
        end

        private

        def require_admin
          response.headers["Cache-Control"] = "private, no-store"
          head :not_found if !current_user.admin? || (ChildSafety.creator_launch? && current_api_key)
        end

        def load_photo
          @photo = MediaAsset.reviewable_by(current_user).find_by(id: params[:id])
          render json: { error: "That photo isn't waiting for a review." }, status: :not_found unless @photo
        end

        def review_purpose
          "photo_review:#{current_user.id}"
        end

        # A draft that was waiting for this review to go out at its time
        # (PendingSchedule): scheduled now, or back to its creator with why.
        def schedule_waiting_post(photo)
          PendingSchedule.photo_settled(photo)
        rescue StandardError => e
          Rails.logger.error("[HeldPhotos] scheduling the post for photo #{photo.id}: #{e.class}: #{e.message}")
        end

        def present(photo, reveal: false)
          profile = photo.user.profile
          preview = if photo.video?
            photo.variants.dig("playback", "key") if reveal
          elsif photo.pilot?
            photo.variants.dig("master", "key") if reveal
          else
            photo.variants.dig("w640", "key") || photo.variants.dig("w320", "key")
          end
          {
            id: photo.id,
            kind: photo.kind,
            status: photo.status,
            manual_review: photo.pilot?,
            flagged: photo.moderation["rekognition_decision"] == "hold" || photo.moderation["child_safety_decision"] == "hold",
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
