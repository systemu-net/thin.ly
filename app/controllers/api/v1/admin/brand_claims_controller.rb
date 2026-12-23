module Api
  module V1
    module Admin
      class BrandClaimsController < ApplicationController
        include BrandClaimAccess

        before_action :require_reviewer

        PAGE_SIZE = 25

        def index
          status = params[:status].presence || "pending_review"
          return claim_not_found unless BrandClaim::REVIEW_STATES.include?(status)

          page = params[:page].to_s.to_i.clamp(1, 100_000)
          scope = BrandClaim.where(status: status)
          if status == "expired"
            scope = scope.or(BrandClaim.due)
          elsif status.in?(BrandClaim::ACTIVE)
            scope = scope.where("expires_at > ?", Time.current)
          end
          claims = scope.includes(:events, profile: :user).order(:id)
            .offset((page - 1) * PAGE_SIZE).limit(PAGE_SIZE + 1).to_a
          render json: {
            claims: claims.take(PAGE_SIZE).map { |claim| claim_json(claim, staff: true) },
            next_page: claims.size > PAGE_SIZE ? page + 1 : nil
          }
        end

        def update
          claim = BrandClaim.find(params[:id])
          claim.decide!(current_user, params[:decision], params[:note])
          render json: { claim: claim_json(claim, staff: true) }
        end

        private

        def require_reviewer
          claim_not_found unless current_user.admin?
        end
      end
    end
  end
end
