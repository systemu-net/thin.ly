module Api
  module V1
    # A creator's membership tiers (CREATOR_PAGES.md §2, phase 3). Editing tiers
    # never calls Stripe: products and prices are made on the creator's account
    # when someone first joins (Memberships::StripeCatalog).
    #
    #   GET    /api/v1/membership_tiers
    #   POST   /api/v1/membership_tiers          { name, price_cents, interval, benefits, welcome_note }
    #   PATCH  /api/v1/membership_tiers/:id      the same fields; a new price is for new members only
    #   DELETE /api/v1/membership_tiers/:id      a tier with members or posts is retired instead:
    #                                            members keep it, posts stay at its price
    #   POST   /api/v1/membership_tiers/reorder  { ids }
    class MembershipTiersController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :require_members
      before_action :set_tier, only: %i[update destroy]

      def index
        render json: listing
      end

      def create
        tier = @profile.membership_tiers.new(position: (@profile.membership_tiers.maximum(:position) || -1) + 1,
                                             currency: currency)
        save(tier, status: :created)
      end

      def update
        renamed = params.key?(:name) && params[:name].to_s.squish != @tier.name
        save(@tier) { Memberships::StripeCatalog.rename!(@tier) if renamed }
      end

      def destroy
        # Deleting a tier that posts are kept for would open those posts to
        # every member, so it's retired like one with members.
        if @tier.memberships.current.exists? || @tier.posts.exists?
          @tier.update!(active: false)
        else
          @tier.destroy!
        end
        render json: listing
      end

      def reorder
        ids = Array(params[:ids]).map(&:to_i)
        own = @profile.membership_tiers.where(id: ids).pluck(:id).to_set
        MembershipTier.transaction do
          ids.select { |id| own.include?(id) }.each_with_index do |id, index|
            MembershipTier.where(id: id).update_all(position: index, updated_at: Time.current)
          end
        end
        render json: listing
      end

      private

      def require_members
        @profile = current_user.profile
        return if @profile&.members_enabled? && current_user.onboarding != "fan"

        render json: { error: "Memberships aren't switched on for your page yet." }, status: :forbidden
      end

      def set_tier
        @tier = @profile.membership_tiers.find_by(id: params[:id])
        render json: { error: "Tier not found" }, status: :not_found unless @tier
      end

      def currency = @profile.support_page&.currency || current_user.creator_account&.default_currency || "USD"

      def save(tier, status: :ok)
        tier.name = params[:name].to_s.squish if params.key?(:name)
        tier.price_cents = params[:price_cents].to_i if params.key?(:price_cents)
        tier.interval = params[:interval].to_s if params.key?(:interval)
        tier.benefits = Array(params[:benefits]).map(&:to_s) if params.key?(:benefits)
        tier.welcome_note = params[:welcome_note].to_s.strip.presence if params.key?(:welcome_note)
        tier.active = ActiveModel::Type::Boolean.new.cast(params[:active]) if params.key?(:active)
        tier.save!
        yield if block_given?
        render json: listing.merge(tier: present(tier)), status: status
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: e.record.errors.full_messages.first, errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      def listing
        tiers = @profile.membership_tiers.to_a
        counts = Membership.current.where(tier_id: tiers.map(&:id)).group(:tier_id).count
        posts = Post.where(min_tier_id: tiers.map(&:id)).group(:min_tier_id).count
        {
          tiers: tiers.map { |tier| present(tier, members: counts[tier.id].to_i, posts: posts[tier.id].to_i) },
          currency: currency,
          limit: PlanEntitlements.limit(current_user, :member_tiers),
          plan: PlanEntitlements.tier(current_user),
          live: SupportPayments.live_page(@profile).present?
        }
      end

      def present(tier, members: nil, posts: nil)
        {
          id: tier.id, name: tier.name, price_cents: tier.price_cents, currency: tier.currency, interval: tier.interval,
          benefits: tier.benefits, welcome_note: tier.welcome_note, active: tier.active, position: tier.position,
          monthly_cents: tier.monthly_cents, members: members.nil? ? tier.members_count : members,
          posts: posts.nil? ? tier.posts.count : posts
        }
      end
    end
  end
end
