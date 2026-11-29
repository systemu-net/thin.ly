module Api
  module V1
    # Keys for the public API, the MCP server and the browser extension.
    # Managed from a signed-in browser only: an API key cannot create or revoke
    # keys, so a leaked one cannot be used to mint more.
    class ApiKeysController < ApplicationController
      before_action :authenticate_user!
      before_action :require_browser_session!
      skip_before_action :verify_authenticity_token

      # GET /api/v1/api_keys
      def index
        render json: {
          api_keys: current_user.api_keys.active.order(created_at: :desc).map { |key| key_json(key) },
          limit: PlanEntitlements.limit(current_user, :api_keys),
          used: PlanEntitlements.used(current_user, :api_keys),
          endpoints: {
            api: "#{base_url}/api/v1",
            mcp: "#{base_url}/mcp"
          }
        }
      end

      # POST /api/v1/api_keys   { name: "Claude Code", access: "full" }
      # The plaintext `token` is in this response and nowhere else, ever.
      def create
        unless PlanEntitlements.allowed?(current_user, :api_keys)
          return render json: { error: PlanEntitlements.upgrade_message(current_user, :api_keys), upgrade: true }, status: :too_many_requests
        end

        key = ApiKey.generate!(user: current_user, name: params[:name], access: params[:access].presence || "full")
        render json: { api_key: key_json(key), token: key.plaintext }, status: :created
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      # DELETE /api/v1/api_keys/:id
      def destroy
        key = current_user.api_keys.find_by(id: params[:id])
        return render json: { error: "API key not found" }, status: :not_found unless key

        key.revoke!
        head :no_content
      end

      private

      def base_url
        ENV["DEV_HOST"].to_s.chomp("/").presence || request.base_url
      end

      def key_json(key)
        { id: key.id, name: key.name, access: key.access, hint: key.token_hint,
          last_used_at: key.last_used_at, revoked_at: key.revoked_at, created_at: key.created_at }
      end
    end
  end
end
