require "rails_helper"

# The @name claimed in the homepage's "claim your page" box, carried into
# sign-up: user[handle] by email, handle with Google. It's checked like a
# rename when the account is made, and anything wrong with it means the usual
# handle from the email instead, never a failed sign-up.
RSpec.describe "Signing up with a claimed handle", type: :request do
  before do
    allow(Stripe::Customer).to receive(:create).and_return(double(id: "cus_test"))
  end

  def sign_up(email, **extra)
    post "/users", params: { user: { email: email, password: "password123", terms_accepted: true, **extra } }, as: :json
    User.find_by(email: email)
  end

  describe "by email" do
    it "claims, then registers, and the page has that handle" do
      get "/api/v1/handles/check", params: { handle: "mirasbakery" }
      expect(response.parsed_body).to include("available" => true)

      user = sign_up("mira@example.com", handle: "mirasbakery")

      expect(response).to have_http_status(:created)
      expect(user.profile.handle).to eq("mirasbakery")
      expect(user.profile.is_public?).to be(true)

      # The next visitor (signing up left this session signed in as Mira, for
      # whom her own handle counts as free).
      reset!
      get "/api/v1/handles/check", params: { handle: "mirasbakery" }
      expect(response.parsed_body).to include("available" => false, "reason" => "taken")
    end

    it "writes the handle the way a rename would" do
      user = sign_up("mira@example.com", handle: "  @MirasBakery ")

      expect(user.profile.handle).to eq("mirasbakery")
    end

    it "falls back to the handle from the email when the claimed one was taken in the meantime" do
      create(:user).profile.update!(handle: "mirasbakery")

      user = sign_up("mira@example.com", handle: "mirasbakery")

      expect(response).to have_http_status(:created)
      expect(user.profile.handle).to eq("mira")
    end

    it "falls back for a reserved or malformed handle" do
      { "ana" => "admin", "ben" => "bad space", "cleo" => "m", "dana" => "m" * 31 }.each do |name, handle|
        user = sign_up("#{name}@example.com", handle: handle)

        expect(response).to have_http_status(:created)
        expect(user.profile.handle).to eq(name)
      end
    end

    it "uses the ordinary email base when a protected alias is submitted directly" do
      user = sign_up("mira@example.com", handle: " @MS.FT ")

      expect(response).to have_http_status(:created)
      expect(user.profile.handle).to eq("mira")
    end

    it "uses a neutral handle when both the claim and email base are protected" do
      user = sign_up("microsoft@example.com", handle: "anthropic-careers")

      expect(response).to have_http_status(:created)
      expect(user.profile.handle).to start_with("member-")
      expect(user.profile.display_name).to be_blank
    end

    # Both passed the uniqueness check; the database's unique index lets only
    # one of them have it.
    it "falls back when someone else signs up with the same handle at the same moment" do
      create(:user).profile.update!(handle: "mirasbakery")
      allow_any_instance_of(ActiveRecord::Validations::UniquenessValidator).to receive(:validate_each)

      user = sign_up("mira@example.com", handle: "mirasbakery")

      expect(response).to have_http_status(:created)
      expect(user.profile.handle).to eq("mira")
    end

    it "ignores a handle that isn't text" do
      user = sign_up("mira@example.com", handle: [ "mirasbakery" ])

      expect(response).to have_http_status(:created)
      expect(user.profile.handle).to eq("mira")
    end

    it "makes the handle from the email when nothing was claimed, as before" do
      user = sign_up("mira@example.com")

      expect(user.profile.handle).to eq("mira")
    end

    it "still turns down a sign-up without accepted terms, claim or not" do
      expect {
        post "/users", params: { user: { email: "mira@example.com", password: "password123", handle: "mirasbakery" } }, as: :json
      }.not_to change(Profile, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "with Google" do
    let(:payload) do
      { "sub" => "109876543210987654321", "email" => "mira@example.com", "email_verified" => true, "name" => "Mira Baker" }
    end

    before { allow(Google::Auth::IDTokens).to receive(:verify_oidc).and_return(payload) }

    def google(**params)
      post "/users/auth/google", params: { id_token: "fake.id.token", terms_accepted: true, **params }, as: :json
      User.find_by(email: payload.fetch("email"))
    end

    it "gives a new account the claimed handle" do
      user = google(handle: "mirasbakery")

      expect(response).to have_http_status(:ok)
      expect(user.profile.handle).to eq("mirasbakery")
      expect(user.profile.display_name).to eq("Mira Baker")
    end

    it "falls back to the handle from the email when the claimed one is taken" do
      create(:user).profile.update!(handle: "mirasbakery")

      user = google(handle: "mirasbakery")

      expect(response).to have_http_status(:ok)
      expect(user.profile.handle).to eq("mira")
    end

    it "leaves an existing account's page address where it is" do
      existing = create(:user, email: "mira@example.com")
      address = existing.profile.handle

      google(handle: "mirasbakery")

      expect(response).to have_http_status(:ok)
      expect(existing.profile.reload.handle).to eq(address)
      expect(Profile.find_by_handle("mirasbakery")).to be_nil
    end

    it "keeps a fan's private page off the claimed name" do
      user = google(handle: "mirasbakery", as: "fan")

      expect(response).to have_http_status(:ok)
      expect(user.profile.handle).to start_with("mira-")
      expect(user.profile.is_public?).to be(false)
    end

    it "does not disguise a protected email base with the random fan suffix" do
      payload["email"] = "microsoft@example.com"
      user = google(as: "fan")

      expect(response).to have_http_status(:ok)
      expect(user.profile.handle).to start_with("member-")
      expect(user.profile.is_public?).to be(false)
    end
  end
end
