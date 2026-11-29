require "rails_helper"

RSpec.describe "A new account's first week", type: :request do
  before do
    allow(Stripe::Customer).to receive(:create).and_return(double(id: "cus_first_#{SecureRandom.hex(3)}"))
    ActionMailer::Base.deliveries.clear
  end

  def welcome_mails
    ActionMailer::Base.deliveries.select { |m| m.subject == "Welcome to thin.ly — three things to do first" }
  end

  it "welcomes a new thin.ly signup by email" do
    post "/users", params: { user: { email: "new@example.com", password: "password123", terms_accepted: true } }, as: :json
    expect(response).to have_http_status(:created)
    expect(welcome_mails.map(&:to)).to eq([ [ "new@example.com" ] ])
    expect(welcome_mails.first.body.to_s).to include("Make my first link").and include("A person reads every one").or include("a person reads every one")
  end

  it "serves and hides the getting-started guide" do
    user = create(:user)
    get "/api/v1/getting_started", headers: auth_headers(user)
    expect(response.parsed_body).to include("done" => 0, "total" => 5, "hidden" => false)

    post "/api/v1/getting_started/hide", headers: auth_headers(user), as: :json
    expect(response.parsed_body["hidden"]).to be(true)
  end

  describe "forgot password" do
    let!(:user) { create(:user, email: "lena@example.com") }

    it "sends a link to the app's reset page and answers the same for unknown addresses" do
      post "/users/password", params: { user: { email: "Lena@example.com" } }, as: :json
      known = response.parsed_body["message"]
      expect(response).to have_http_status(:ok)

      post "/users/password", params: { user: { email: "nobody@example.com" } }, as: :json
      expect(response.parsed_body["message"]).to eq(known)

      mail = ActionMailer::Base.deliveries.find { |m| m.to == [ "lena@example.com" ] && m.subject.to_s.match?(/password/i) }
      expect(mail).to be_present
      expect(mail.from).to eq([ "notifications@thin.ly" ])
      expect(mail.body.to_s).to include("/reset-password?token=")
    end

    it "sets the new password with the emailed token, once" do
      token = user.send_reset_password_instructions
      put "/users/password", params: { user: { reset_password_token: token, password: "brand-new-pass", password_confirmation: "brand-new-pass" } }, as: :json
      expect(response).to have_http_status(:ok)
      expect(user.reload.valid_password?("brand-new-pass")).to be(true)
      # The link went to this address, so the address is theirs.
      expect(user).to be_email_verified

      put "/users/password", params: { user: { reset_password_token: token, password: "another-pass1", password_confirmation: "another-pass1" } }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["message"]).to eq("This link has expired or was already used. Ask for a new one.")
    end

    it "limits how often one address can be sent a link" do
      store = {}
      allow(RequestThrottle).to receive(:allow?) { |key, limit:, period:| (store[key] = store[key].to_i + 1) <= limit } # rubocop:disable Lint/UnusedBlockArgument
      4.times { post "/users/password", params: { user: { email: "lena@example.com" } }, as: :json }
      expect(response).to have_http_status(:too_many_requests)
    end
  end
end
