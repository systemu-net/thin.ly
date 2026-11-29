module Api
  module V1
    # Owner-side management of the current user's public @handle profile.
    # (The public, by-handle read endpoint lives in PublicProfilesController.)
    class ProfilesController < ApplicationController
      # The handle check is public: the homepage's "claim your page" box asks it
      # before there is an account.
      before_action :authenticate_user!, except: :check_handle
      skip_before_action :verify_authenticity_token

      # The check runs as people type (the fields wait a moment between keys).
      HANDLE_CHECKS_PER_MINUTE = 30

      # GET /api/v1/profile
      def show
        @profile = current_profile
        render :show, status: :ok
      end

      # PATCH /api/v1/profile
      def update
        @profile = current_profile

        if @profile.update(merged_profile_attributes)
          render :show, status: :ok
        else
          render json: { errors: @profile.errors.full_messages }, status: :unprocessable_content
        end
      end

      # POST /api/v1/profile/publish
      # Makes the profile live (first publish stamps published_at).
      def publish
        @profile = current_profile
        @profile.update!(published_at: Time.current)
        render :show, status: :ok
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      # PUT /api/v1/profile/cover { media_id }
      # A photo the owner just uploaded (POST /api/v1/media) becomes the wide
      # photo across the top of their page. The one it replaces is deleted.
      def update_cover
        @profile = current_profile
        asset = current_user.media_assets.find_by(id: params[:media_id])
        return render json: { error: "Photo not found" }, status: :not_found unless asset
        unless asset.ready? || asset.held?
          return render json: { error: "That photo isn't ready yet. Try again in a moment." }, status: :unprocessable_content
        end

        previous = @profile.cover_media_asset
        if @profile.update(cover_media_asset: asset)
          previous.destroy if previous && previous.id != asset.id
          render json: cover_payload, status: :ok
        else
          render json: { error: @profile.errors.full_messages.first }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/profile/cover
      # Back to the page's colour; the photo itself is deleted.
      def destroy_cover
        @profile = current_profile
        previous = @profile.cover_media_asset
        @profile.update_columns(cover_media_asset_id: nil, updated_at: Time.current) if previous
        previous&.destroy
        render json: cover_payload, status: :ok
      end

      # GET /api/v1/handles/check?handle=foo
      # Live availability check for the editor's handle field and the homepage's
      # "claim your page" box. No account needed; signed in, your own handle
      # counts as free.
      #
      # It answers only what /@foo already shows anyone: whether a page has that
      # address (a private page shows a placeholder there, so it counts as
      # taken too). The answer is the same for every kind of page and carries
      # nothing about whose it is, and each IP gets a limited number of checks.
      def check_handle
        unless RequestThrottle.allow?("handles:check:#{request.remote_ip}", limit: HANDLE_CHECKS_PER_MINUTE, period: 60)
          return render json: { error: "That's a lot of checking. Try again in a minute." }, status: :too_many_requests
        end

        handle = params[:handle].to_s.strip.downcase.delete_prefix("@")
        available, reason = handle_availability(handle)
        render json: { handle: handle, available: available, reason: reason }, status: :ok
      end

      private

      def cover_payload
        { cover_photo: @profile.cover_photo_json }.merge(@profile.cover_owner_json)
      end

      # Strong params. socials/privacy are jsonb; we merge partial updates into
      # the existing blobs and restrict to known keys so a PATCH can't wipe or
      # inject arbitrary keys.
      def merged_profile_attributes
        permitted = params.require(:profile).permit(
          :handle, :display_name, :bio, :location, :website, :accent, :hide_offensive_comments,
          socials: Profile::SOCIAL_KEYS.map(&:to_sym),
          privacy: Profile::PRIVACY_KEYS.map(&:to_sym),
          social_order: [],
          hidden_words: []
        )

        # Hidden words (phase 4): the whole list, replaced; an empty list
        # clears it. Profile tidies and checks it.
        permitted[:hidden_words] = Array(permitted[:hidden_words]).map(&:to_s) if params[:profile].key?(:hidden_words)

        # social_order is a full ordered list (replaced, not merged) — keep only
        # known keys, drop dupes, preserve the client's order.
        if permitted.key?(:social_order)
          permitted[:social_order] = Array(permitted[:social_order]).map(&:to_s).uniq & Profile::SOCIAL_KEYS
        end

        if permitted.key?(:socials)
          incoming = permitted[:socials].to_h.stringify_keys.slice(*Profile::SOCIAL_KEYS)
          permitted[:socials] = current_profile.socials.to_h.merge(incoming)
        end

        if permitted.key?(:privacy)
          incoming = permitted[:privacy].to_h.stringify_keys.slice(*Profile::PRIVACY_KEYS)
            .transform_values { |v| ActiveModel::Type::Boolean.new.cast(v) }
          permitted[:privacy] = current_profile.privacy.to_h.merge(incoming)
        end

        permitted
      end

      def handle_availability(handle)
        return [ false, "too_short" ] if handle.length < 2
        return [ false, "too_long" ] if handle.length > 30
        return [ false, "invalid" ] unless handle.match?(Profile::HANDLE_FORMAT)
        return [ false, "reserved" ] if Profile::RESERVED_HANDLES.include?(handle)

        taken = Profile.where("lower(handle) = ?", handle)
        taken = taken.where.not(id: current_profile.id) if current_user
        return [ false, "taken" ] if taken.exists?

        [ true, nil ]
      end
    end
  end
end
