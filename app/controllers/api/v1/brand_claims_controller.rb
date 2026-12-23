module Api
  module V1
    class BrandClaimsController < ApplicationController
      include BrandClaimAccess

      def index
        render json: {
          account: { email: current_user.email, email_verified: current_user.email_verified?, handle: current_profile.handle },
          claims: my_claims.includes(:profile).order(id: :desc).limit(50).map { |claim| claim_json(claim) }
        }
      end

      def create
        claim = BrandClaim.apply!(current_user, params[:handle])
        render json: { claim: claim_json(claim) }, status: :created
      end

      def verify
        claim = my_claims.find(params[:id])
        claim.verify!
        render json: { claim: claim_json(claim) }
      end

      def destroy
        my_claims.find(params[:id]).cancel!
        head :no_content
      end

      private

      def my_claims
        BrandClaim.where(profile: current_profile)
      end
    end
  end
end
