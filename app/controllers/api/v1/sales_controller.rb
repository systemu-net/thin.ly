module Api
  module V1
    # The sales cockpit: thin.ly's own revenue, the customers at risk and the
    # free accounts ready to pay. Sales and admin roles only — it lists every
    # customer's email and what they pay.
    class SalesController < ApplicationController
      # Token-authenticated JSON API, like the rest of /api/v1: there is no
      # browser form, so the Rails CSRF check has nothing to verify.
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :require_browser_session!
      before_action :require_staff!

      # GET /api/v1/sales/cockpit
      def cockpit
        payload = SalesCockpit.call
        contacts = last_contacts(payload[:save_list].map { |row| row[:user_id] } + payload[:leads].map { |row| row[:user_id] })
        payload[:save_list].each { |row| row[:contacted] = contacts[row[:user_id]] }
        payload[:leads].each { |row| row[:contacted] = contacts[row[:user_id]] }
        payload[:me] = { handle: current_user.profile&.handle, role: current_user.role }
        render json: payload, status: :ok
      end

      # POST /api/v1/sales/contacts { user_id, kind: "save" | "lead", note }
      # Marks that a rep reached out, so three reps don't email the same person.
      def contact
        customer = User.find_by(id: params[:user_id])
        return render json: { error: "That customer no longer exists." }, status: :not_found unless customer

        kind = %w[save lead].include?(params[:kind]) ? params[:kind] : "save"
        event = AccountEvent.record!(
          user: customer,
          name: "sales.contacted",
          properties: {
            kind: kind,
            by_user_id: current_user.id,
            by: current_user.profile&.handle || current_user.email,
            note: params[:note].to_s.gsub(/[[:cntrl:]]/, " ").strip.first(280).presence
          }
        )
        render json: { contacted: contact_json(event) }, status: :created
      end

      private

      def require_staff!
        return if current_user&.staff?

        render json: { error: "The sales cockpit is for the thin.ly team." }, status: :forbidden
      end

      def last_contacts(user_ids)
        AccountEvent.named("sales.contacted").where(user_id: user_ids.uniq)
                    .order(occurred_at: :desc)
                    .each_with_object({}) { |event, map| map[event.user_id] ||= contact_json(event) }
      end

      def contact_json(event)
        { by: event.properties["by"], at: event.occurred_at.iso8601, kind: event.properties["kind"], note: event.properties["note"] }
      end
    end
  end
end
