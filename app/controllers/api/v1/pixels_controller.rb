module Api
  module V1
    # Pixel manager: the customer's saved ad-platform pixel ids.
    class PixelsController < ApplicationController
      before_action :authenticate_user!
      skip_before_action :verify_authenticity_token
      before_action :set_pixel, only: %i[update destroy]

      # GET /api/v1/pixels
      def index
        pixels = current_user.tracking_pixels.order(:id).to_a
        usage = PixelAttachment.where(tracking_pixel_id: pixels.map(&:id)).group(:tracking_pixel_id).count

        render json: {
          pixels: pixels.map { |p| pixel_json(p, usage[p.id].to_i) },
          providers: TrackingPixel.catalog,
          consent_modes: [
            { key: "skip_regulated", label: "Skip the EU, UK & Switzerland", detail: "Never fire for visitors in consent-regulated regions. The safe default." },
            { key: "ask", label: "Ask first", detail: "Visitors in those regions are asked on the way through; the pixel fires only if they allow it." },
            { key: "always", label: "Always fire", detail: "You confirm you already have a lawful basis for marketing cookies for every visitor." }
          ],
          limit: PlanEntitlements.limit(current_user, :pixels),
          used: pixels.size
        }
      end

      # POST /api/v1/pixels
      def create
        unless PlanEntitlements.allowed?(current_user, :pixels)
          return render json: { error: PlanEntitlements.upgrade_message(current_user, :pixels), upgrade: true }, status: :too_many_requests
        end

        pixel = current_user.tracking_pixels.build(pixel_params)
        if pixel.save
          render json: { pixel: pixel_json(pixel, 0) }, status: :created
        else
          render json: { errors: pixel.errors.full_messages }, status: :unprocessable_content
        end
      end

      # PATCH /api/v1/pixels/:id
      def update
        if @pixel.update(pixel_params.slice(:name, :active, :consent_mode))
          render json: { pixel: pixel_json(@pixel, @pixel.pixel_attachments.count) }
        else
          render json: { errors: @pixel.errors.full_messages }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/pixels/:id
      def destroy
        @pixel.destroy!
        head :no_content
      end

      private

      def set_pixel
        @pixel = current_user.tracking_pixels.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Pixel not found" }, status: :not_found
      end

      def pixel_params
        source = params[:pixel].presence || params
        source.permit(:provider, :pixel_id, :name, :active, :consent_mode)
      end

      def pixel_json(pixel, attachments)
        {
          id: pixel.id, provider: pixel.provider, provider_name: pixel.provider_name, pixel_id: pixel.pixel_id,
          name: pixel.name, active: pixel.active, consent_mode: pixel.consent_mode,
          attached_to: attachments, created_at: pixel.created_at
        }
      end
    end
  end
end
