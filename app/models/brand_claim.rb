# The only path that assigns a protected identity. All state transitions and
# their audit events commit with the handle change or roll back together.
# == Schema Information
#
# Table name: brand_claims
#
#  id            :bigint           not null, primary key
#  dns_token     :string
#  domain        :string           not null
#  expires_at    :datetime         not null
#  handle        :string           not null
#  status        :string           default("pending_dns"), not null
#  verified_at   :datetime
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  profile_id    :bigint           not null
#  renewal_of_id :bigint
#
# Indexes
#
#  index_brand_claims_on_profile_id             (profile_id)
#  index_brand_claims_on_renewal_of_id          (renewal_of_id)
#  index_brand_claims_on_status_and_expires_at  (status,expires_at)
#  one_approved_brand_per_profile               (profile_id) UNIQUE WHERE ((status)::text = 'approved'::text)
#  one_approved_claim_per_brand                 (handle) UNIQUE WHERE ((status)::text = 'approved'::text)
#  one_pending_claim_per_profile                (profile_id) UNIQUE WHERE ((status)::text = ANY ((ARRAY['pending_dns'::character varying, 'pending_review'::character varying])::text[]))
#
# Foreign Keys
#
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#  fk_rails_...  (renewal_of_id => brand_claims.id) ON DELETE => nullify
#
class BrandClaim < ApplicationRecord
  class Denied < StandardError; end

  PENDING = %w[pending_dns pending_review].freeze
  ACTIVE = (PENDING + %w[approved]).freeze
  REVIEW_STATES = %w[pending_review approved rejected revoked expired].freeze

  belongs_to :profile
  belongs_to :renewal_of, class_name: "BrandClaim", optional: true
  has_many :events, -> { order(id: :desc) }, class_name: "BrandClaimEvent"
  scope :active, -> { where(status: ACTIVE) }
  scope :due, -> { active.where(expires_at: ..Time.current) }

  def self.apply!(applicant, handle)
    brand = ProtectedBrand.canonical(HandlePolicy.normalize(handle))
    raise Denied, "Choose an organization available for verification." unless brand&.claimable?
    raise Denied, "Create a creator profile before applying." if applicant.fan?

    applicant.with_lock("FOR NO KEY UPDATE") do
      profile = applicant.profile
      raise Denied, "Create your profile first." unless profile
      profile.lock!
      where(profile: profile).due.each(&:expire!)
      current = active.where(profile: profile)
      previous = current.find_by(status: "approved")
      if current.where(status: PENDING).exists? || (previous && !(previous.handle == brand.handle && previous.renewable?))
        raise Denied, "You already have an active application or organization."
      end
      claim = new(profile: profile, handle: brand.handle, domain: brand.domain, renewal_of: previous,
        dns_token: SecureRandom.hex(24), expires_at: 7.days.from_now)
      claim.check_email!(applicant)
      claim.ensure_available!
      claim.save!
      claim.events.create!(actor: applicant, status: claim.status)
      claim
    end
  end

  def self.withdraw_for!(profile)
    active.where(profile: profile).each do |claim|
      claim.with_identity_lock do
        claim.close!(claim.status == "approved" ? "revoked" : "cancelled", nil, "Account email changed.") if claim.status.in?(ACTIVE)
      end
    end
  end

  def brand = ProtectedBrand.canonical(handle)
  def dns_name = "_thinly-brand.#{domain}"
  def dns_value = "thinly-brand=#{dns_token}"
  def lapsed? = status.in?(ACTIVE) && expires_at <= Time.current
  def renewable? = status == "approved" && expires_at > Time.current && expires_at <= 30.days.from_now

  def verify!
    check_dns!("pending_dns")
    with_identity_lock do |applicant|
      check_pending!("pending_dns")
      check_email!(applicant)
      transition!("pending_review", applicant, verified_at: Time.current, expires_at: 14.days.from_now)
    end
  end

  def decide!(reviewer, decision, note)
    raise Denied, "An independent administrator must review this claim." unless reviewer.admin? && profile.user_id != reviewer.id
    raise Denied, "Add a review note of up to 1,000 characters." unless note.is_a?(String) && note.strip.length.in?(1..1000)
    check_dns!("pending_review") if decision == "approve"

    with_identity_lock do |applicant|
      raise Denied, "This verification has expired." if lapsed?
      raise Denied, "Administrator access required." unless reviewer.reload.admin?
      case decision
      when "approve"
        check_pending!("pending_review")
        check_email!(applicant)
        ensure_available!
        finish_approval!(reviewer, note)
      when "reject"
        check_pending!("pending_review")
        close!("rejected", reviewer, note)
      when "revoke"
        raise Denied, "Only approved claims can be revoked." unless status == "approved"
        close!("revoked", reviewer, note)
      else
        raise Denied, "Choose approve, reject or revoke."
      end
    end
  end

  def cancel!
    with_identity_lock do |applicant|
      raise Denied, "Only pending applications can be cancelled." unless status.in?(PENDING) && !lapsed?
      close!("cancelled", applicant, nil)
    end
  end

  def expire!
    with_identity_lock { close!("expired", nil, "Verification period ended.") if lapsed? }
  end

  def check_email!(applicant)
    unless brand&.claimable? && brand.domain == domain && applicant.email_verified? &&
        applicant.email.to_s.partition("@").last.downcase == domain
      raise Denied, "Sign in with a verified @#{domain} work email to apply."
    end
  end

  def ensure_available!
    if Profile.where("lower(handle) = ?", handle).where.not(id: profile_id).exists?
      raise Denied, "This handle is already assigned. Contact support for a review."
    end
  end

  # Serialize against ordinary email and profile changes in the same lock
  # order. Never wait for a DNS lookup while holding a database lock.
  def with_identity_lock
    transaction do
      # New post links reference this user while holding the profile lock.
      # Don't block their foreign key checks while waiting for the profile.
      applicant = User.lock("FOR NO KEY UPDATE").find(profile.user_id)
      locked_profile = Profile.lock.find(profile_id)
      lock!
      self.profile = locked_profile
      yield applicant
    end
  end

  def close!(state, actor, note)
    release = status == "approved" && profile.handle == handle
    state = "expired" if lapsed?
    transition!(state, actor, note: note)
    return unless release

    BrandClaim.where(renewal_of_id: id, status: PENDING).each do |renewal|
      renewal.close!("cancelled", actor, "Original approval ended.")
    end
    profile.update!(handle: Profile.generate_unique_handle("member-#{SecureRandom.hex(6)}"))
  end

  private

  def finish_approval!(reviewer, note)
    previous = renewal_of
    if previous
      previous.lock!
      unless previous.renewable? && previous.profile_id == profile_id && previous.handle == handle && profile.handle == handle
        raise Denied, "The original approval ended. Start a new application."
      end
      # Supersede the old proof without releasing or renaming the profile.
      previous.update!(status: "expired", expires_at: Time.current)
      previous.events.create!(status: "expired", actor: reviewer, note: "Replaced by renewal ##{id}.")
    end
    transition!("approved", reviewer, note: note, expires_at: 1.year.from_now)
    profile.update!(handle: handle) unless profile.handle == handle
  end

  def check_pending!(expected)
    raise Denied, "This application is no longer pending." unless status == expected
    raise Denied, "This application has expired. Start a new one." if lapsed?
  end

  def check_dns!(expected)
    check_pending!(expected)
    check_email!(profile.user)
    unless dns_token.present? && CustomDomains::Resolver.new.txt(dns_name).include?(dns_value)
      raise Denied, "DNS record not found yet. Check the name and value, then try again."
    end
  end

  def transition!(state, actor, note: nil, **changes)
    changes[:dns_token] = nil unless state == "pending_review"
    update!(status: state, **changes)
    events.create!(actor: actor, status: state, note: note&.strip)
  end
end
