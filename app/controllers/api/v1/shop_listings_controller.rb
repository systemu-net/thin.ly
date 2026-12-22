module Api
  module V1
    class ShopListingsController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :require_creator
      rescue_from ActiveRecord::RecordInvalid, ShopFile::Invalid, with: :invalid

      def index
        render json: catalog
      end

      def create
        listing = current_profile.shop_listings.new(kind: params[:kind], currency: currency)
        save_listing(listing)
      end

      def update
        listing = current_profile.shop_listings.find_by(id: params[:id])
        return head :not_found unless listing

        save_listing(listing)
      end

      private

      def require_creator
        no_store
        head :forbidden if current_user.fan?
      end

      # A support page only ever holds a supported currency; a Stripe account can hold
      # any (for example SEK), so its currency is used only when the shop supports it.
      def currency
        account_currency = current_user.creator_account&.default_currency
        current_profile.support_page&.currency ||
          (account_currency if LinkCampaign::CURRENCIES.include?(account_currency)) || "USD"
      end

      def catalog
        listings = current_profile.shop_listings.includes(:product_link, :channel_links).order(created_at: :desc, id: :desc)
        {
          listings: listings.map do |item|
            item.card.merge(published: item.published?, filename: item.filename, channels: item.channel_links.map(&:shop_details))
          end,
          ready: !!ShopListing.ready?(current_profile), currency: currency,
          fee_bps: PlanEntitlements.support_fee(current_user)[:bps],
          payments_enabled: SupportPayments.enabled?, storage_enabled: MediaStorage.configured?
        }
      end

      def save_listing(listing)
        unless RequestThrottle.allow?("shop:edit:#{current_user.id}", limit: 30, period: 60)
          return render json: { error: "Try again in a minute." }, status: :too_many_requests
        end

        listing.assign_attributes(params.permit(:title, :description, :amount_cents, :published, :cover_key))
        listing.delivery_days = params[:delivery_days] if listing.commission? && params.key?(:delivery_days)
        if listing.published? && listing.published_changed? && !ShopListing.ready?(current_profile)
          raise ShopFile::Invalid, "Make the page public and set up payments before publishing."
        end

        current_profile.with_lock do
          if listing.new_record? && current_profile.shop_listings.count >= ShopListing::LIMIT
            raise ShopFile::Invalid, "This page already has #{ShopListing::LIMIT} items. Edit an existing item."
          end
          if !listing.new_record? && params[:version].to_s != listing.lock_version.to_s
            raise ShopFile::Invalid, "This listing changed. Reload before editing."
          end
          if params[:file] && !listing.commission?
            ShopFile.attach!(listing, params[:file])
          else
            listing.save!
          end
        end
        render json: catalog
      rescue ActiveRecord::StaleObjectError
        render json: { error: "This listing changed. Reload before editing." }, status: :conflict
      rescue Aws::Errors::ServiceError
        render json: { error: "Couldn't store this file." }, status: :service_unavailable
      end

      def invalid(exception)
        render json: { error: exception.message }, status: :unprocessable_content
      end
    end
  end
end
