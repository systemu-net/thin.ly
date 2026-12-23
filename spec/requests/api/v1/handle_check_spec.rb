require "rails_helper"

# GET /api/v1/handles/check without an account: the homepage's "claim your
# page" box asking whether an @name is free. (Signed in, the editor's check
# also counts the owner's own handle as free: profile_spec.rb.)
RSpec.describe "Handle check, signed out", type: :request do
  before do
    allow(Stripe::Customer).to receive(:create).and_return(double(id: "cus_test"))
  end

  def check(handle, ip: "203.0.113.7")
    get "/api/v1/handles/check", params: { handle: handle }, env: { "REMOTE_ADDR" => ip }
    response.parsed_body
  end

  it "needs no account to say a free handle is free" do
    expect(check("mirasbakery")).to eq("handle" => "mirasbakery", "available" => true, "reason" => nil)
    expect(response).to have_http_status(:ok)
  end

  it "reads a handle the way the page address does" do
    expect(check("  @MirasBakery ")).to eq("handle" => "mirasbakery", "available" => true, "reason" => nil)
  end

  it "says a handle someone has is taken, whatever its case" do
    create(:user).profile.update!(handle: "mira")

    expect(check("mira")).to eq("handle" => "mira", "available" => false, "reason" => "taken")
    expect(check("MIRA")).to eq("handle" => "mira", "available" => false, "reason" => "taken")
  end

  # /@hiddenpage already shows anyone a placeholder for a private page, so
  # "taken" tells nobody anything new; the answer says nothing about whose
  # page it is or what kind.
  it "answers the same for a private page as for a public one" do
    create(:user).profile.update!(handle: "openpage")
    hidden = create(:user).profile
    hidden.update!(handle: "hiddenpage", privacy: hidden.privacy.merge("is_public" => false))

    expect(check("openpage")).to eq("handle" => "openpage", "available" => false, "reason" => "taken")
    expect(check("hiddenpage")).to eq("handle" => "hiddenpage", "available" => false, "reason" => "taken")
  end

  it "says a reserved handle is reserved" do
    expect(check("admin")).to eq("handle" => "admin", "available" => false, "reason" => "reserved")
    expect(check("settings")).to include("available" => false, "reason" => "reserved")
    expect(check("EU")).to include("available" => false, "reason" => "reserved")
    expect(check("1inked1n")).to include("available" => false, "reason" => "reserved")
    expect(check("off1cial-orac1e")).to include("available" => false, "reason" => "protected", "brand_handle" => "oracle")
  end

  it "identifies the enrolled organization for protected names, even when occupied" do
    create(:user).profile.update_column(:handle, "microsoft")

    %w[microsoft msft m1crosoft2026 official.microsoft].each do |handle|
      expect(check(handle)).to eq(
        "handle" => handle, "available" => false, "reason" => "protected",
        "brand_handle" => "microsoft", "brand_name" => "Microsoft"
      )
    end
    expect(check(" @Anthropic-Careers ")).to eq(
      "handle" => "anthropic-careers", "available" => false, "reason" => "protected",
      "brand_handle" => "anthropic", "brand_name" => "Anthropic"
    )
  end

  it "does not offer a claim for a brand without an enrolled domain" do
    %w[google g00gle google_recovery apple.support].each do |handle|
      expect(check(handle)).to eq("handle" => handle, "available" => false, "reason" => "reserved")
    end
    expect(check("apple123")).to include("available" => true, "reason" => nil)
    expect(check("meta123")).to include("available" => false, "reason" => "protected", "brand_handle" => "meta")
  end

  it "says why something can't be a handle" do
    expect(check("bad space")).to include("available" => false, "reason" => "invalid")
    expect(check("mira!")).to include("available" => false, "reason" => "invalid")
    expect(check("m")).to include("available" => false, "reason" => "too_short")
    expect(check("")).to include("available" => false, "reason" => "too_short")
    expect(check("m" * 31)).to include("available" => false, "reason" => "too_long")
  end

  it "doesn't count a page as the visitor's own without an account" do
    owner = create(:user)

    expect(check(owner.profile.handle)).to include("available" => false, "reason" => "taken")

    get "/api/v1/handles/check", params: { handle: owner.profile.handle }, headers: auth_headers(owner)
    expect(response.parsed_body).to include("available" => true)
  end

  describe "how often" do
    around { |example| with_fake_redis { example.run } }

    it "gives each IP 30 checks a minute, then asks it to wait" do
      travel_to(Time.zone.local(2026, 11, 28, 12, 0, 5)) do
        30.times { check("mira") }
        expect(response).to have_http_status(:ok)

        check("mira")
        expect(response).to have_http_status(:too_many_requests)
        expect(response.parsed_body).to eq("error" => "That's a lot of checking. Try again in a minute.")

        # Someone on another address isn't held up.
        expect(check("mira", ip: "198.51.100.4")).to include("available" => true)
        expect(response).to have_http_status(:ok)
      end

      travel_to(Time.zone.local(2026, 11, 28, 12, 1, 5)) do
        expect(check("mira")).to include("available" => true)
      end
    end

    it "holds a signed-in caller to the same limit" do
      owner = create(:user)
      allow(RequestThrottle).to receive(:allow?).and_return(false)

      get "/api/v1/handles/check", params: { handle: "mira" }, headers: auth_headers(owner)
      expect(response).to have_http_status(:too_many_requests)
      expect(RequestThrottle).to have_received(:allow?).with("handles:check:127.0.0.1", limit: 30, period: 60)
    end
  end
end
