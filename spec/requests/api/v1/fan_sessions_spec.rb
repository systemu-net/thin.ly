require "rails_helper"

# CREATOR_PAGES.md phase 1: a visitor on a creator's page signs up with an
# emailed code, no password, and gets a light fan account.
RSpec.describe "Fan sign-in with an emailed code", type: :request do
  include AuthHelpers

  let!(:creator) { create(:user) }
  let(:handle) { creator.profile.handle }

  before { ActionMailer::Base.deliveries.clear }

  def ask(email, **extra)
    post "/api/v1/fans/sign_in_link", params: { email: email, terms_accepted: true, return_to: "/@#{handle}" }.merge(extra), as: :json
  end

  def code_from_last_email
    ActionMailer::Base.deliveries.last.subject[/\A(\d{6})/, 1]
  end

  describe "asking for a code" do
    it "emails a 6-digit code and a link, naming the creator they came from" do
      ask("fan@example.com")

      expect(response).to have_http_status(:accepted)
      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq([ "fan@example.com" ])
      expect(mail.subject).to match(/\A\d{6} is your code to continue on @#{Regexp.escape(handle)}\z/)
      expect(mail.html_part.body.to_s).to include("/sign-in/link?token=")
    end

    it "answers the same for a new address and an existing account" do
      create(:user, email: "known@example.com")

      ask("known@example.com")
      known = response.parsed_body
      ask("nobody@example.com")

      expect(response.parsed_body.except("email")).to eq(known.except("email"))
    end

    it "makes no account until the code is used" do
      expect { ask("fresh@example.com") }.not_to change(User, :count)
    end

    it "needs a real address and the Terms" do
      ask("not-an-email")
      expect(response).to have_http_status(:unprocessable_content)

      post "/api/v1/fans/sign_in_link", params: { email: "fan@example.com" }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("Terms")
    end

    it "stops one place asking for too many codes" do
      with_fake_redis do
        10.times { |i| ask("fan#{i}@example.com") }
        expect(response).to have_http_status(:accepted)

        ask("one-more@example.com")
        expect(response).to have_http_status(:too_many_requests)
      end
    end
  end

  describe "using the code" do
    it "creates a fan account: private profile, no links campaign, no Stripe customer, no sales email" do
      expect(Stripe::Customer).not_to receive(:create)
      expect(UserNotificationWorker).not_to receive(:perform_in)
      ask("Newfan@Example.com", name: "Anna Fan", attribution: { params: { ref: handle } })
      code = code_from_last_email

      post "/api/v1/fans/sign_in", params: { email: "newfan@example.com", code: code }, as: :json

      expect(response).to have_http_status(:ok)
      user = User.find_by!(email: "newfan@example.com")
      expect(user).to be_fan
      expect(user.stripe_id).to be_nil
      expect(user.link_campaigns).to be_empty
      expect(user.profile.is_public?).to be(false)
      expect(user.profile.display_name).to eq("Anna Fan")
      expect(user.profile.handle).to match(/\Anewfan-[a-z0-9]{4}\z/)
      expect(user.signup_attribution.dig("params", "ref")).to eq(handle)
      expect(response.parsed_body["return_to"]).to eq("/@#{handle}")
      expect(response.parsed_body.dig("user", "onboarding")).to eq("fan")
    end

    it "signs them in for six months, like remember-me" do
      ask("fan@example.com")
      post "/api/v1/fans/sign_in", params: { email: "fan@example.com", code: code_from_last_email }, as: :json

      token = response.headers["Authorization"].to_s.delete_prefix("Bearer ")
      payload = JWT.decode(token, nil, false).first
      expect(payload["exp"] - Time.current.to_i).to be > 150.days.to_i

      get "/api/v1/current_user", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("user", "onboarding")).to eq("fan")
    end

    it "signs an existing creator in as themselves" do
      existing = create(:user, email: "creator@example.com")
      ask("creator@example.com")

      post "/api/v1/fans/sign_in", params: { email: "creator@example.com", code: code_from_last_email }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("user", "id")).to eq(existing.id)
      expect(existing.reload).not_to be_fan
    end

    it "works with the emailed link instead of the code" do
      _link, token, = SignInLink.issue(email: "linkfan@example.com", terms_accepted: true)

      post "/api/v1/fans/sign_in", params: { token: token }, as: :json

      expect(response).to have_http_status(:ok)
      expect(User.find_by(email: "linkfan@example.com")).to be_fan
    end

    it "refuses a wrong code, in words" do
      ask("fan@example.com")

      post "/api/v1/fans/sign_in", params: { email: "fan@example.com", code: "999999" == code_from_last_email ? "111111" : "999999" }, as: :json

      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body["error"]).to include("didn't work")
      expect(response.headers["Authorization"]).to be_blank
    end

    it "drops a return address that leaves the site" do
      ask("fan@example.com", return_to: "//evil.example")

      post "/api/v1/fans/sign_in", params: { email: "fan@example.com", code: code_from_last_email }, as: :json

      expect(response.parsed_body["return_to"]).to be_nil
    end
  end

  describe "Google, from a creator's page" do
    it "makes a fan account and sends no creator welcome email" do
      payload = { "email_verified" => true, "sub" => "g-123", "email" => "gfan@example.com", "name" => "Gina Fan" }
      allow(Google::Auth::IDTokens).to receive(:verify_oidc).and_return(payload)

      post "/users/auth/google", params: { id_token: "x", terms_accepted: true, as: "fan" }, as: :json

      user = User.find_by!(email: "gfan@example.com")
      expect(user).to be_fan
      expect(user.profile.display_name).to eq("Gina Fan")
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "still makes a creator account from the normal sign-up" do
      payload = { "email_verified" => true, "sub" => "g-456", "email" => "gcreator@example.com" }
      allow(Google::Auth::IDTokens).to receive(:verify_oidc).and_return(payload)
      allow(Stripe::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_g"))

      post "/users/auth/google", params: { id_token: "x", terms_accepted: true }, as: :json

      expect(User.find_by!(email: "gcreator@example.com")).not_to be_fan
    end
  end
end
