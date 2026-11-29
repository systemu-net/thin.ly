require "rails_helper"

# Where a signup came from, for crediting reps and referrers in the sales
# cockpit; and the "last seen" stamp that tells an active customer from one
# who quietly stopped coming back.
RSpec.describe "Signup attribution and last seen", type: :request do
  before { allow(Stripe::Customer).to receive(:create).and_return(double(id: "cus_attr_#{SecureRandom.hex(3)}")) }

  def register(email, attribution)
    post "/users", params: { user: { email: email, password: "password123", terms_accepted: true }, attribution: attribution },
                   as: :json
  end

  it "stores the ref and UTM tags of a new signup, cleaned and bounded" do
    register("new@example.com", { params: { ref: "Maria", utm_source: "linkedin\r\nBcc: x", evil: "drop me" },
                                  landing: "/register?ref=maria", referrer: "https://www.linkedin.com/" })

    expect(response).to have_http_status(:created)
    attribution = User.find_by!(email: "new@example.com").signup_attribution
    expect(attribution).to include("source" => "ref", "landing" => "/register?ref=maria")
    expect(attribution["params"]).to eq("ref" => "maria", "utm_source" => "linkedin Bcc: x")
  end

  it "keeps an organic signup's column empty and refuses a malformed ref" do
    register("organic@example.com", nil)
    register("odd@example.com", { params: { ref: "<script>" } })

    expect(User.find_by!(email: "organic@example.com").signup_attribution).to be_nil
    expect(User.find_by!(email: "odd@example.com").signup_attribution).to be_nil
  end

  it "accepts the blob as JSON text, as a form post sends it" do
    register("json@example.com", { params: { ref: "kai" } }.to_json)
    expect(User.find_by!(email: "json@example.com").signup_attribution.dig("params", "ref")).to eq("kai")
  end

  describe "Google sign-in" do
    let(:payload) { { "email_verified" => true, "sub" => "g-#{SecureRandom.hex(4)}", "email" => "g@example.com" } }

    before do
      allow(Google::Auth::IDTokens).to receive(:verify_oidc).and_return(payload)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("GOOGLE_CLIENT_ID").and_return("client-id")
    end

    it "credits only the signup the link actually produced" do
      post "/users/auth/google", params: { id_token: "t", terms_accepted: true, attribution: { params: { ref: "maria" } } }, as: :json
      expect(User.find_by!(email: "g@example.com").signup_attribution.dig("params", "ref")).to eq("maria")

      post "/users/auth/google", params: { id_token: "t", attribution: { params: { ref: "someone_else" } } }, as: :json
      expect(User.find_by!(email: "g@example.com").signup_attribution.dig("params", "ref")).to eq("maria")
    end
  end

  it "records when a signed-in customer was last seen, at most every 15 minutes" do
    user = create(:user)
    travel_to(Time.zone.parse("2026-11-26 09:00")) { get "/api/v1/current_user", headers: auth_headers(user) }
    expect(user.reload.last_seen_at).to eq(Time.zone.parse("2026-11-26 09:00"))

    travel_to(Time.zone.parse("2026-11-26 09:10")) { get "/api/v1/current_user", headers: auth_headers(user) }
    expect(user.reload.last_seen_at).to eq(Time.zone.parse("2026-11-26 09:00"))

    travel_to(Time.zone.parse("2026-11-26 09:20")) { get "/api/v1/current_user", headers: auth_headers(user) }
    expect(user.reload.last_seen_at).to eq(Time.zone.parse("2026-11-26 09:20"))
  end
end
