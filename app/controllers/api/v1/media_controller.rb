module Api
  module V1
    # Photos for creator pages (CREATOR_PAGES.md §9). The browser asks for a
    # place to put the original, puts it there itself (S3 in production), says
    # it's done, and polls until the sizes are ready. An API client or agent
    # with a link to a photo can hand over the link instead (MediaImport).
    #
    #   POST   /api/v1/media             { content_type, byte_size } → { media, upload }
    #   POST   /api/v1/media             { url, alt_text }           → { media } (202; poll until ready)
    #   POST   /api/v1/media/:id/complete
    #   GET    /api/v1/media/:id
    #   DELETE /api/v1/media/:id
    #   PUT    /api/v1/media/uploads/:token   development and test only: S3's stand-in
    #
    # Creating takes an Idempotency-Key header (IdempotentRequests).
    class MediaController < ApplicationController
      include IdempotentRequests

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!, except: :local_upload
      before_action :ensure_uploads, only: %i[create complete local_upload]
      before_action :set_asset, only: %i[show complete update destroy]
      idempotent :create

      def create
        if Rails.env.production? && !RekognitionUsage.available?
          return render json: { error: RekognitionUsage::PAUSED }, status: :service_unavailable
        end
        unless MediaAsset.upload_allowed?(current_user)
          return render json: { error: "That's a lot of photos in an hour. Give it a little while." }, status: :too_many_requests
        end
        return import if params.key?(:url)

        content_type = params[:content_type].to_s.downcase
        byte_size = params[:byte_size].to_i
        video = content_type == MediaAsset::VIDEO_TYPE
        return video_disabled if video && !MediaStorage.video_uploads_enabled?(current_user)
        if video && !RequestThrottle.allow?("media:video:#{current_user.id}", limit: 10, period: 1.hour.to_i)
          return render json: { error: "You can upload up to 10 videos an hour." }, status: :too_many_requests
        end
        unless video || MediaAsset::IMAGE_TYPES.key?(content_type)
          return render json: { error: "Photos can be JPEG, PNG, WebP, GIF or HEIC." }, status: :unprocessable_content
        end
        limit = video ? MediaAsset::MAX_VIDEO_BYTES : MediaAsset::MAX_IMAGE_BYTES
        if byte_size > limit
          return render json: { error: "#{video ? 'Videos' : 'Photos'} can be up to #{limit / 1.megabyte} MB." }, status: :content_too_large
        end
        return render json: { error: "That file is empty." }, status: :unprocessable_content unless byte_size.positive?

        asset = current_user.media_assets.create!(content_type: content_type, byte_size: byte_size,
          kind: video ? "video" : "image", visibility: video ? "private" : "public")
        render json: { media: asset.api_json, upload: MediaStorage.backend.upload_target(asset.upload_key, content_type: content_type, byte_size: byte_size) },
               status: :created
      end

      # Safe to call twice: once the photo is on its way, this only reports it.
      def complete
        return video_disabled if @asset.video? && !MediaStorage.video_uploads_enabled?(current_user)
        return render json: { media: @asset.api_json } unless @asset.status == "uploading"

        arrived = MediaStorage.backend.head(@asset.upload_key)
        return render json: { error: "The photo didn't arrive. Try again." }, status: :unprocessable_content unless arrived

        if arrived[:byte_size] > @asset.size_limit || (@asset.video? && arrived[:byte_size] != @asset.byte_size)
          @asset.update!(status: "failed", error: "Invalid file size. Try uploading again.")
          MediaStorage.backend.delete(@asset.upload_key)
          return render json: { media: @asset.api_json }, status: :content_too_large
        end

        @asset.with_lock do
          return render json: { media: @asset.api_json } unless @asset.status == "uploading"

          @asset.update!(status: "uploaded", uploaded_at: Time.current, byte_size: arrived[:byte_size])
        end
        if @asset.video? && Rails.env.production?
          MediaProcessJob.set(queue: :video).perform_later(@asset.id)
        else
          MediaProcessJob.perform_later(@asset.id)
        end
        render json: { media: @asset.reload.api_json }, status: :accepted
      end

      def show
        render json: { media: @asset.api_json }
      end

      # PATCH /api/v1/media/:id { focal_x, focal_y, alt_text }
      # Moving the focal point re-cuts the grid tile around it (phase 2). A
      # page's cover has no tile: its focal point is where the page shows it.
      def update
        if params.key?(:alt_text)
          @asset.alt_text = params[:alt_text].to_s.gsub(/[[:cntrl:]]/, " ").squish.first(MediaAsset::ALT_TEXT_LIMIT).presence
        end
        moved = params.key?(:focal_x) || params.key?(:focal_y)
        if moved
          @asset.crop = @asset.crop.merge(
            "focal_x" => params.fetch(:focal_x, @asset.focal_x).to_f.clamp(0.0, 1.0).round(4),
            "focal_y" => params.fetch(:focal_y, @asset.focal_y).to_f.clamp(0.0, 1.0).round(4)
          )
        end
        @asset.save!
        MediaPipeline.new(@asset).recrop! if moved && @asset.ready? && !@asset.cover?
        render json: { media: @asset.reload.api_json }
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: e.record.errors.full_messages.first }, status: :unprocessable_content
      end

      def destroy
        if @asset.post_id?
          return render json: { error: "Remove this photo by editing its post." }, status: :unprocessable_content
        end

        @asset.destroy!
        head :no_content
      end

      # The development and test stand-in for a presigned S3 PUT: the address
      # carries a signed, 15-minute claim to one key and one content type.
      def local_upload
        return head :not_found unless MediaStorage.local?

        claims = MediaStorage.backend.upload_claims(params[:token])
        return head :forbidden unless claims
        return head :unsupported_media_type unless request.media_type == claims["content_type"]

        limit = claims["content_type"] == MediaAsset::VIDEO_TYPE ? MediaAsset::MAX_VIDEO_BYTES : MediaAsset::MAX_IMAGE_BYTES
        data = request.body.read(limit + 1).to_s
        return head :content_too_large if data.bytesize > limit

        MediaStorage.backend.write(claims["key"], data)
        head :ok
      end

      private

      def video_disabled
        render json: { error: "Video uploads are unavailable." }, status: :service_unavailable
      end

      # A photo from a link: fetched by the server (https, public addresses
      # only), then made ready in the background like an upload.
      def import
        asset = MediaImport.call(user: current_user, url: params[:url], alt_text: params[:alt_text])
        render json: { media: asset.api_json }, status: :accepted
      rescue MediaImport::Error => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      def ensure_uploads
        return if MediaStorage.photo_uploads_enabled?(current_user)

        render json: { error: "Photos are being switched on — they'll be here soon." }, status: :service_unavailable
      end

      def set_asset
        @asset = current_user.media_assets.find_by(id: params[:id])
        render json: { error: "Photo not found" }, status: :not_found unless @asset
      end
    end
  end
end
