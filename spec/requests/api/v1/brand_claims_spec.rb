require "rails_helper"

RSpec.describe "Brand claims", type: :request do
  let(:owner) { create(:user, email: "brandteam@microsoft.com", email_verified_at: Time.current) }
  let(:admin) { create(:user, role: "admin") }
  let(:note) { "Authority confirmed with the corporate communications team." }
  let(:txt) { {} }
  let(:claim) do
    apply_for
    expect(response).to have_http_status(:created)
    response.parsed_body.fetch("claim")
  end

  before do
    resolver = instance_double(CustomDomains::Resolver)
    allow(resolver).to receive(:txt) { |name| txt.fetch(name, []) }
    allow(CustomDomains::Resolver).to receive(:new).and_return(resolver)
  end

  def expect_error(status = :unprocessable_content)
    expect(response).to have_http_status(status)
    expect(response.parsed_body).to match("error" => a_string_matching(/\S/))
  end

  def apply_for(handle = "microsoft", user: owner, **extra)
    post "/api/v1/brand_claims", params: { handle: handle, **extra }, headers: auth_headers(user), as: :json
  end

  def owner_claims(user = owner)
    get "/api/v1/brand_claims", headers: auth_headers(user)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("claims" => a_kind_of(Array),
      "account" => { "email" => user.email, "email_verified" => user.reload.email_verified?, "handle" => user.profile.reload.handle })
    response.parsed_body.fetch("claims").each do |row|
      expect(row.keys & %w[applicant_email review_note]).to be_empty
      expect(row.keys & %w[dns_name dns_value]).to be_empty unless row["status"] == "pending_dns"
    end
  end

  def admin_claims(status, page: 1)
    get "/api/v1/admin/brand_claims", params: { status: status, page: page }, headers: auth_headers(admin)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to match("claims" => a_kind_of(Array), "next_page" => nil)
    response.parsed_body.fetch("claims").each do |row|
      expect(row.fetch("status")).to eq(status)
      expect(row.keys & %w[dns_name dns_value]).to be_empty
    end
  end

  def verify_claim(claim, user: owner)
    post "/api/v1/brand_claims/#{claim.fetch("id")}/verify", headers: auth_headers(user), as: :json
  end

  def publish_txt(claim)
    records = txt[claim.fetch("dns_name")] ||= [ "unrelated-record" ]
    records << claim.fetch("dns_value")
  end

  def submit_for_review(claim, user: owner)
    publish_txt(claim)
    verify_claim(claim, user: user)
    expect(response).to have_http_status(:ok)
    pending = response.parsed_body.fetch("claim")
    expect(pending).to include("id" => claim["id"], "status" => "pending_review", "verified_at" => a_kind_of(String))
    expect(pending.keys & %w[dns_name dns_value applicant_email review_note]).to be_empty
    pending
  end

  def decide(claim, decision, reviewer: admin, reason: note)
    patch "/api/v1/admin/brand_claims/#{claim.fetch("id")}",
      params: { decision: decision, note: reason }, headers: auth_headers(reviewer), as: :json
  end

  def reviewed_claim(status)
    expect(response).to have_http_status(:ok)
    row = response.parsed_body.fetch("claim")
    expect(row).to include("id" => claim["id"], "status" => status)
    if status == "approved"
      expect(row["applicant_email"]).to eq(owner.email)
    else
      expect(row).not_to have_key("applicant_email")
    end
    expect(row.keys & %w[dns_name dns_value]).to be_empty
    row
  end

  it "requires authentication for every owner and admin action" do
    get "/api/v1/brand_claims"
    expect_error(:unauthorized)
    post "/api/v1/brand_claims", params: { handle: "microsoft" }, as: :json
    expect_error(:unauthorized)
    post "/api/v1/brand_claims/1/verify", as: :json
    expect_error(:unauthorized)
    delete "/api/v1/brand_claims/1", as: :json
    expect_error(:unauthorized)
    get "/api/v1/admin/brand_claims"
    expect_error(:unauthorized)
    patch "/api/v1/admin/brand_claims/1", params: { decision: "approve", note: note }, as: :json
    expect_error(:unauthorized)
  end

  it "requires email, DNS and independent review before renaming the existing profile for one year" do
    profile = owner.profile
    original = profile.handle
    expect(claim).to include(
      "id" => an_instance_of(Integer), "handle" => "microsoft", "brand_name" => "Microsoft",
      "domain" => "microsoft.com", "status" => "pending_dns", "profile_handle" => original,
      "created_at" => a_kind_of(String), "expires_at" => a_kind_of(String), "verified_at" => nil,
      "dns_name" => a_string_matching(/\.microsoft\.com\.?\z/), "dns_value" => a_string_matching(/\S/)
    )
    expect(claim.keys & %w[applicant_email review_note]).to be_empty
    expect(owner_claims).to eq([ claim ])
    expect(admin_claims("pending_review")).to be_empty

    pending = submit_for_review(claim)
    expect(owner_claims).to eq([ pending ])
    expect(profile.reload.handle).to eq(original)
    expect(profile.official_brand).to be_nil
    expect(admin_claims("pending_review")).to contain_exactly(
      a_hash_including("id" => claim["id"], "applicant_email" => owner.email, "profile_handle" => original)
    )
    expect(admin_claims("pending_review", page: 2)).to be_empty

    travel 1.hour do
      decide(claim, "approve")
      approved = reviewed_claim("approved")
      expect(approved).to include("profile_handle" => "microsoft", "review_note" => note)
      expect(Time.iso8601(approved.fetch("expires_at"))).to eq(1.year.from_now)
      expect(admin_claims("pending_review")).to be_empty
      expect(admin_claims("approved")).to contain_exactly(a_hash_including("id" => claim["id"], "review_note" => note))
      expect(owner_claims).to contain_exactly(a_hash_including("id" => claim["id"], "status" => "approved"))
      expect(profile.reload).to have_attributes(user_id: owner.id, handle: "microsoft")
      expect(profile.official_brand).to eq(ProtectedBrand.match("microsoft"))

      get "/api/v1/profiles/microsoft"
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => profile.id, "handle" => "microsoft", "official_organization" => "Microsoft")
      expect(response.body).not_to include(owner.email, note, claim["dns_name"], claim["dns_value"])
    end
  end

  describe "eligibility" do
    it "requires a signed-in browser for owner and staff actions, even for full-access keys" do
      [ [ owner, "/api/v1/brand_claims" ], [ admin, "/api/v1/admin/brand_claims" ] ].each do |user, path|
        key = ApiKey.generate!(user: user, name: "Test")
        get path, headers: { "Authorization" => "Bearer #{key.plaintext}" }
        expect_error(:forbidden)
      end
    end

    it "throttles repeated checks without contacting DNS or modifying a claim" do
      pending = claim
      allow(RequestThrottle).to receive(:allow?).and_return(false)
      expect(CustomDomains::Resolver).not_to receive(:new)
      verify_claim(pending)
      expect_error(:too_many_requests)
      expect(owner_claims.first["status"]).to eq("pending_dns")
    end

    it "accepts each enrolled organization's own verified domain and keeps its address pending" do
      %w[cisco oracle meta anthropic microsoft].each do |handle|
        applicant = create(:user, email: "authorized@#{handle}.com", email_verified_at: Time.current)
        apply_for(handle, user: applicant)
        expect(response).to have_http_status(:created)
        expect(response.parsed_body["claim"]).to include("handle" => handle, "domain" => "#{handle}.com", "status" => "pending_dns")
        expect(applicant.profile.reload.handle).not_to eq(handle)
      end
    end

    it "requires a verified account address even when the domain matches" do
      owner.update!(email_verified_at: nil)
      apply_for
      expect_error
      expect(owner_claims).to be_empty
    end

    it "does not accept a lookalike domain or trust a supplied email or domain" do
      outsider = create(:user, email: "team@notmicrosoft.com", email_verified_at: Time.current)
      apply_for(user: outsider, applicant_email: owner.email, domain: "notmicrosoft.com")
      expect_error
      expect(owner_claims(outsider)).to be_empty
    end

    it "requires a canonical registered handle and its own matching domain" do
      apply_for("unlistedbrand")
      expect_error
      apply_for("msft")
      expect_error
      apply_for("cisco")
      expect_error
      expect(owner_claims).to be_empty
    end

    it "does not let a paid badge substitute for corporate email or unlock a protected handle" do
      paid = paying_customer(plan: "creator", email_verified_at: Time.current)
      expect(paid.profile.verified_badge?).to be(true)
      apply_for(user: paid)
      expect_error

      patch "/api/v1/profile", params: { profile: { handle: "microsoft" } }, headers: auth_headers(paid), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(paid.profile.reload.handle).not_to eq("microsoft")
      expect(paid.profile.official_brand).to be_nil
    end

    it "rejects duplicate applications without replacing the DNS challenge" do
      first = claim
      apply_for
      expect_error
      expect(owner_claims).to eq([ first ])
    end
  end

  describe "ownership and DNS" do
    it "hides another employee's claim and refuses to verify or cancel it" do
      colleague = create(:user, email: "colleague@microsoft.com", email_verified_at: Time.current)
      publish_txt(claim)
      expect(owner_claims(colleague)).to be_empty
      verify_claim(claim, user: colleague)
      expect_error(:not_found)
      expect(response.body).not_to include(owner.email, claim["dns_value"])
      delete "/api/v1/brand_claims/#{claim["id"]}", headers: auth_headers(colleague)
      expect_error(:not_found)
      expect(owner_claims).to eq([ claim ])
    end

    it "keeps the claim pending for missing or inexact TXT records" do
      verify_claim(claim)
      expect_error
      txt[claim["dns_name"]] = [ "#{claim["dns_value"]}-wrong" ]
      verify_claim(claim)
      expect_error
      expect(owner_claims).to eq([ claim ])
    end

    it "rejects a different email even when reverified at the same company" do
      publish_txt(claim)
      owner.update!(email: "another@microsoft.com")
      owner.verify_email!
      verify_claim(claim)
      expect_error
      expect(admin_claims("pending_review")).to be_empty
    end

    it "refuses late DNS proof" do
      publish_txt(claim)
      travel_to(Time.iso8601(claim.fetch("expires_at")) + 1.second) do
        verify_claim(claim)
        expect_error
        expect(admin_claims("pending_review")).to be_empty
      end
    end

    it "lets the owner cancel before DNS and prevents reuse of the challenge" do
      delete "/api/v1/brand_claims/#{claim["id"]}", headers: auth_headers(owner)
      expect(response).to have_http_status(:no_content)
      expect(owner_claims).to contain_exactly(a_hash_including("id" => claim["id"], "status" => "cancelled"))
      publish_txt(claim)
      verify_claim(claim)
      expect_error
    end

    it "does not let staff skip DNS verification" do
      publish_txt(claim)
      decide(claim, "approve")
      expect_error
      expect(owner_claims).to eq([ claim ])
    end
  end

  describe "manual review" do
    before { submit_for_review(claim) }

    it "hides the review queue and decisions from members and sales staff" do
      [ owner, create(:user, role: "sales") ].each do |user|
        get "/api/v1/admin/brand_claims", params: { status: "pending_review" }, headers: auth_headers(user)
        expect_error(:not_found)
        decide(claim, "approve", reviewer: user)
        expect_error(:not_found)
      end
      expect(owner_claims.first).to include("status" => "pending_review")
    end

    it "does not allow an admin to approve their own application" do
      owner.update!(role: "admin")
      decide(claim, "approve", reviewer: owner)
      expect_error
      expect(owner.profile.reload.official_brand).to be_nil
      expect(admin_claims("pending_review").first).to include("id" => claim["id"])
    end

    it "requires a valid decision and a nonblank review note" do
      decide(claim, "approve", reason: "   ")
      expect_error
      decide(claim, "publish")
      expect_error
      expect(owner_claims.first).to include("status" => "pending_review")
    end

    it "rechecks the TXT record at approval" do
      txt.clear
      decide(claim, "approve")
      expect_error
      expect(owner.profile.reload.handle).to eq(claim["profile_handle"])
      expect(owner.profile.official_brand).to be_nil
    end

    it "rechecks the applicant's email at approval" do
      owner.update!(email: "newteam@microsoft.com")
      owner.verify_email!
      decide(claim, "approve")
      expect_error
      expect(owner.profile.reload.handle).to eq(claim["profile_handle"])
    end

    it "does not approve a claim that expired waiting for review" do
      pending = owner_claims.first
      travel_to(Time.iso8601(pending.fetch("expires_at")) + 1.second) do
        decide(claim, "approve")
        expect_error
        expect(owner.profile.reload.handle).to eq(claim["profile_handle"])
        expect(owner.profile.official_brand).to be_nil
      end
    end

    it "never transfers a handle occupied while the application was waiting" do
      incumbent = paying_customer(plan: "creator")
      # Simulate a pre-existing protected handle, bypassing ordinary rename validation.
      incumbent.profile.update_column(:handle, "microsoft")
      decide(claim, "approve")
      expect_error
      expect(Profile.find_by_handle("microsoft")).to eq(incumbent.profile)
      expect(incumbent.profile.reload.user_id).to eq(incumbent.id)
      expect(incumbent.profile.official_brand).to be_nil
      expect(owner.profile.reload).to have_attributes(user_id: owner.id, handle: claim["profile_handle"])
      expect(owner.profile.official_brand).to be_nil
    end

    it "cannot approve two applicants for the same handle, even with both TXT records in place" do
      colleague = create(:user, email: "colleague@microsoft.com", email_verified_at: Time.current)
      apply_for(user: colleague)
      expect(response).to have_http_status(:created)
      other = response.parsed_body.fetch("claim")
      expect(other["dns_value"]).not_to eq(claim["dns_value"])
      submit_for_review(other, user: colleague)

      decide(claim, "approve")
      reviewed_claim("approved")
      decide(other, "approve")
      expect_error
      expect(Profile.find_by_handle("microsoft")).to eq(owner.profile)
      expect(colleague.profile.reload.handle).to eq(other["profile_handle"])
      expect(colleague.profile.official_brand).to be_nil
    end

    it "removes a cancelled application from review and prevents stale approval" do
      delete "/api/v1/brand_claims/#{claim["id"]}", headers: auth_headers(owner)
      expect(response).to have_http_status(:no_content)
      expect(owner_claims.first).to include("status" => "cancelled")
      expect(admin_claims("pending_review")).to be_empty
      decide(claim, "approve")
      expect_error
    end

    it "keeps rejection notes staff-only and leaves the existing profile alone" do
      decide(claim, "reject", reason: "Authorization could not be confirmed.")
      rejected = reviewed_claim("rejected")
      expect(rejected).to include("review_note" => "Authorization could not be confirmed.")
      expect(admin_claims("rejected")).to contain_exactly(a_hash_including("id" => claim["id"], "review_note" => rejected["review_note"]))
      expect(owner_claims.first).to include("status" => "rejected")
      expect(owner.profile.reload.handle).to eq(claim["profile_handle"])
      expect(owner.profile.official_brand).to be_nil
    end
  end

  describe "an approved claim" do
    let!(:approval) do
      submit_for_review(claim)
      decide(claim, "approve")
      reviewed_claim("approved")
    end

    it "cannot be cancelled or renamed through ordinary profile settings" do
      delete "/api/v1/brand_claims/#{claim["id"]}", headers: auth_headers(owner)
      expect_error
      patch "/api/v1/profile", params: { profile: { bio: "Company news" } }, headers: auth_headers(owner), as: :json
      expect(response).to have_http_status(:ok)
      patch "/api/v1/profile", params: { profile: { handle: "differentname" } }, headers: auth_headers(owner), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(owner.profile.reload).to have_attributes(handle: "microsoft", bio: "Company news")
      expect(owner.profile.official_brand).to eq(ProtectedBrand.match("microsoft"))
    end

    it "cannot assign a second brand to the same profile" do
      # Keep the first approval in place: normal email changes withdraw it.
      owner.update_columns(email: "brandteam@cisco.com", email_verified_at: Time.current)
      apply_for("cisco")
      expect_error
      expect(owner_claims).to contain_exactly(a_hash_including("id" => claim["id"], "status" => "approved"))
      expect(owner.profile.reload.handle).to eq("microsoft")
    end

    it "revokes official status and stops the protected handle resolving to the former owner" do
      decide(claim, "revoke", reason: "Corporate authorization withdrawn.")
      expect(reviewed_claim("revoked")).to include("review_note" => "Corporate authorization withdrawn.")
      expect(admin_claims("approved")).to be_empty
      expect(admin_claims("revoked").first).to include("id" => claim["id"], "review_note" => "Corporate authorization withdrawn.")
      expect(owner_claims.first).to include("status" => "revoked")
      expect(owner.profile.reload.user_id).to eq(owner.id)
      expect(owner.profile.handle).not_to eq("microsoft")
      expect(owner.profile.official_brand).to be_nil
      get "/api/v1/profiles/microsoft"
      expect(response).to have_http_status(:not_found)
    end

    it "renews only with fresh DNS proof and an independent decision, without moving the page" do
      apply_for
      expect_error
      travel_to(Time.iso8601(approval.fetch("expires_at")) - 20.days) do
        expect(owner_claims.first.fetch("renewable")).to be(true)
        apply_for
        expect(response).to have_http_status(:created)
        renewal = response.parsed_body.fetch("claim")
        expect(renewal["renewal"]).to be(true)
        expect(renewal["dns_value"]).not_to eq(claim["dns_value"])
        verify_claim(renewal)
        expect_error
        expect(owner.profile.reload.official_brand&.handle).to eq("microsoft")
        submit_for_review(renewal)
        decide(renewal, "approve")
        expect(response).to have_http_status(:ok)
        expect(owner.profile.reload.handle).to eq("microsoft")
        expect(owner.profile.official_brand&.handle).to eq("microsoft")
        expect(admin_claims("approved").pluck("id")).to eq([ renewal["id"] ])
        expect(admin_claims("expired").pluck("id")).to eq([ approval["id"] ])
        expect(BrandClaim.find(renewal["id"]).events.reorder(:id).pluck(:status)).to eq(%w[pending_dns pending_review approved])
      end
    end

    it "withdraws the badge, address and pending renewal on email change" do
      travel_to(Time.iso8601(approval.fetch("expires_at")) - 20.days) do
        apply_for
        renewal = response.parsed_body.fetch("claim")
        submit_for_review(renewal)
        owner.update!(email: "next@example.test")
        expect(owner.profile.reload.official_brand).to be_nil
        expect(owner.profile.handle).not_to eq("microsoft")
        expect(BrandClaim.active.where(profile: owner.profile)).to be_empty
        expect(admin_claims("revoked").first).not_to have_key("applicant_email")
        decide(renewal, "approve")
        expect_error
      end
    end

    it "loses official status when the approval expires" do
      travel_to(Time.iso8601(approval.fetch("expires_at")) + 1.second) do
        expect(owner.profile.reload.official_brand).to be_nil
        expect(admin_claims("expired")).to contain_exactly(a_hash_including("id" => claim["id"], "status" => "expired"))
        decide(claim, "revoke")
        expect_error
        2.times { BrandClaimExpiryJob.new.perform }
        expect(owner.profile.reload.handle).not_to eq("microsoft")
        expect(BrandClaim.find(claim["id"]).events.where(status: "expired").count).to eq(1)
      end
    end
  end
end
