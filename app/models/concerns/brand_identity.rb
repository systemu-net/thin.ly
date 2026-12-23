module BrandIdentity
  extend ActiveSupport::Concern

  included do
    has_one :approved_brand_claim, -> { where(status: "approved") }, class_name: "BrandClaim"
  end

  # The handle remains locked even if a badge has lapsed, until the claim
  # is closed. Never authorize a rename from a cached association.
  def approved_brand
    return unless persisted?
    claim_handle = BrandClaim.where(profile_id: id, status: "approved").pick(:handle)
    ProtectedBrand.canonical(claim_handle)
  end

  def official_brand
    brand = ProtectedBrand.canonical(handle)
    return unless brand&.claimable?

    claim = approved_brand_claim
    return unless claim && claim.handle == handle && claim.expires_at.future?
    brand if brand.domain == claim.domain
  end
end
