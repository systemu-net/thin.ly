module BrandClaimAccess
  extend ActiveSupport::Concern

  included do
    skip_before_action :verify_authenticity_token
    before_action :authenticate_user!
    before_action :require_claim_session
    before_action :limit_claim_requests, except: :index

    rescue_from BrandClaim::Denied do |error|
      render json: { error: error.message }, status: :unprocessable_content
    end
    rescue_from ActiveRecord::RecordNotFound do
      claim_not_found
    end
    rescue_from ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid do
      render json: { error: "This identity is unavailable. Refresh your claims and try again." }, status: :unprocessable_content
    end
  end

  private

  def require_claim_session
    response.headers["Cache-Control"] = "no-store"
    render json: { error: "Sign in to thin.ly to manage organization claims." }, status: :forbidden if current_api_key
  end

  def limit_claim_requests
    return if RequestThrottle.allow?("brand-claims:#{current_user.id}", limit: 15, period: 60)

    render json: { error: "Too many requests. Please wait a minute." }, status: :too_many_requests
  end

  def claim_not_found
    render json: { error: "Claim not found." }, status: :not_found
  end

  def claim_json(claim, staff: false)
    data = {
      id: claim.id, handle: claim.handle, brand_name: claim.brand&.name || claim.handle,
      domain: claim.domain, status: claim.lapsed? ? "expired" : claim.status,
      renewable: claim.renewable?, renewal: claim.renewal_of_id.present?,
      created_at: claim.created_at.iso8601, expires_at: claim.expires_at.iso8601,
      verified_at: claim.verified_at&.iso8601, profile_handle: claim.profile.handle
    }
    if staff
      data[:applicant_email] = claim.profile.user.email if data[:status].in?(%w[pending_review approved])
      data[:review_note] = claim.events.first&.note
    elsif data[:status] == "pending_dns"
      data.merge!(dns_name: claim.dns_name, dns_value: claim.dns_value)
    end
    data
  end
end
