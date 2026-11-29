module Api
  module V1
    # Issues presigned S3 URLs so the browser can upload images directly to S3.
    class UploadsController < ApplicationController
      # The local upload address is signed: like a presigned S3 PUT, it is the
      # permission, so it takes no sign-in.
      before_action :authenticate_user!, except: :local_upload
      skip_before_action :verify_authenticity_token

      # POST /api/v1/uploads/presign  { content_type: "image/png" }
      def presign
        unless S3Uploads.configured?
          return render json: { error: "Image storage is not configured" }, status: :service_unavailable
        end

        data = S3Uploads.presign(content_type: params[:content_type], user_id: current_user.id)
        render json: data, status: :ok
      rescue ArgumentError => e
        render json: { error: e.message }, status: :unprocessable_content
      rescue Aws::Errors::ServiceError => e
        Rails.logger.error("Presign error: #{e.class}: #{e.message}")
        render json: { error: "Could not prepare the upload." }, status: :bad_gateway
      end

      # PUT /api/v1/uploads/local/:token — development and test only: the
      # stand-in for the presigned S3 PUT, so the image stays on this machine.
      def local_upload
        return head :not_found unless S3Uploads.local?

        claims = S3Uploads.local_claims(params[:token])
        return head :forbidden unless claims
        return head :unsupported_media_type unless request.media_type == claims["content_type"]

        data = request.body.read(S3Uploads::MAX_BYTES + 1).to_s
        return head :content_too_large if data.bytesize > S3Uploads::MAX_BYTES

        S3Uploads.local_write(claims["key"], data)
        head :ok
      end
    end
  end
end
