module Api
  module V1
    class ShopOrdersController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!, except: %i[checkout confirm]
      before_action :no_store
      rescue_from ActiveRecord::RecordInvalid, ShopCheckout::Invalid, ShopFile::Invalid, with: :invalid

      def checkout
        return head :unauthorized unless current_user || params[:guest_key].present?
        return head :unauthorized if !current_user && request.authorization.present?

        unless RequestThrottle.allow?("shop:checkout:#{throttle_key}", limit: 10, period: 60)
          return render json: { error: "Try again in a minute." }, status: :too_many_requests
        end
        listing = ShopListing.listed.find_by(id: params[:id])
        return head :not_found unless listing
        return head :unauthorized if !current_user && listing.commission?

        url = ShopCheckout.new(listing: listing, buyer: current_user, version: params[:version], brief: params[:brief],
                               cid: params[:cid], guest_key: params[:guest_key]).call
        render json: { url: url }, status: :created
      rescue SupportPayments::Unavailable => e
        render json: { error: e.message }, status: :service_unavailable
      end

      def confirm
        return head :not_found if params[:session_id].blank?
        guest = params[:guest] == "1"
        return head :unauthorized unless guest || current_user
        return head :too_many_requests unless RequestThrottle.allow?("shop:confirm:#{throttle_key}", limit: 60, period: 60)

        scope = guest ? ShopOrder.guest_downloads : current_user.purchases
        order = scope.find_by(stripe_checkout_session_id: params[:session_id].to_s)
        return head :not_found unless order

        if order.status == "pending" && SupportPayments.enabled?
          session = Stripe::Checkout::Session.retrieve(order.stripe_checkout_session_id, { stripe_account: order.stripe_account_id })
          order.settle!(session)
        end
        status = case order.status
        when "pending" then "pending"
        when "failed", "refunded" then "failed"
        else "paid"
        end
        if guest
          render json: { status: status, order_number: status == "paid" ? order.id : nil }
        else
          render json: { status: status, order: status == "paid" ? order.details : nil }
        end
      rescue Stripe::StripeError, SupportPayments::Unavailable
        render json: { status: "pending" }
      end

      def index
        sales = params[:view] == "sales"
        scope = sales ? current_profile.shop_orders : current_user.purchases
        orders = scope.settled.includes(shop_listing: :profile).order(id: :desc)
        orders = orders.where("shop_orders.id < ?", params[:before].to_i) if params[:before].present?
        rows = orders.limit(21).to_a
        render json: { orders: rows.first(20).map { |order| order.details(sales: sales) }, next_cursor: rows.size > 20 ? rows[19].id : nil }
      end

      def update
        order = current_profile.shop_orders.find_by(id: params[:id])
        return head :not_found unless order

        order.fulfill!(params[:step], params[:file])
        render json: order.details(sales: true)
      rescue Aws::Errors::ServiceError
        render json: { error: "Couldn't store the file. Please try again." }, status: :service_unavailable
      end

      def download
        order = current_user.purchases.settled.find_by(id: params[:id])
        return head :not_found unless order&.downloadable?
        return head :service_unavailable unless MediaStorage.configured?

        send_data ShopFile.read(order.file_key), filename: order.filename, type: "application/octet-stream", disposition: "attachment"
      rescue Errno::ENOENT, Aws::Errors::ServiceError
        render json: { error: "Couldn't retrieve your file. Try again soon." }, status: :service_unavailable
      end

      private

      def throttle_key
        current_user&.id || "ip:#{request.remote_ip}"
      end

      def invalid(exception)
        render json: { error: exception.message }, status: :unprocessable_content
      end
    end
  end
end
