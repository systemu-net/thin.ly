require "rails_helper"

RSpec.describe "A fan's corner", type: :request do
  include AuthHelpers

  # A fan signs in with an emailed link or code, which shows the address is
  # theirs (FanAccounts.for_link!).
  let(:fan) { create(:user, email: "fan@example.com", onboarding: "fan").verify_email! }
  let(:creator) { create(:user) }
  let!(:page) { make_creator_ready(creator, handle: "maria") }

  describe "GET /api/v1/fan/home" do
    it "lists the creators they supported, signed in or earlier as a guest with the same email" do
      other = create(:user)
      other_page = make_creator_ready(other, handle: "lena")
      create_paid_support(page, supporter_user: fan)
      create_paid_support(page, supporter_user: fan)
      guest = create_paid_support(other_page)
      guest.update_columns(supporter_email: "FAN@example.com")

      get "/api/v1/fan/home", headers: auth_headers(fan)

      expect(response).to have_http_status(:ok)
      creators = response.parsed_body["creators"]
      expect(creators.map { |row| row["handle"] }).to match_array(%w[maria lena])
      expect(creators.find { |row| row["handle"] == "maria" }["supports"]).to eq(2)
    end

    it "leaves out guest supports for an address the account hasn't shown is theirs" do
      someone = create(:user, email: "someone@example.com")
      guest = create_paid_support(page)
      guest.update_columns(supporter_email: "someone@example.com")

      get "/api/v1/fan/home", headers: auth_headers(someone)

      expect(response.parsed_body["creators"]).to be_empty
    end

    it "leaves out a creator whose page went private" do
      create_paid_support(page, supporter_user: fan)
      creator.profile.update!(privacy: creator.profile.privacy.merge("is_public" => false))

      get "/api/v1/fan/home", headers: auth_headers(fan)

      expect(response.parsed_body["creators"]).to eq([])
    end

    it "needs a signed-in person" do
      get "/api/v1/fan/home"
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "POST /api/v1/fan/become_creator" do
    it "gives them what a creator gets at signup" do
      fan.profile.update!(privacy: Profile::DEFAULT_PRIVACY.merge("is_public" => false))
      allow(Stripe::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_new"))
      expect(UserNotificationWorker).to receive(:perform_in).with(UserNotifier::NOTIFY_DELAY, fan.id)

      post "/api/v1/fan/become_creator", headers: auth_headers(fan)

      expect(response).to have_http_status(:ok)
      fan.reload
      expect(fan).not_to be_fan
      expect(fan.stripe_id).to eq("cus_new")
      expect(fan.profile.is_public?).to be(true)
      expect(fan.link_campaigns.where(default: true)).to exist
    end

    it "changes nothing when Stripe is down" do
      allow(Stripe::Customer).to receive(:create).and_raise(Stripe::APIConnectionError.new("down"))

      post "/api/v1/fan/become_creator", headers: auth_headers(fan)

      expect(response).to have_http_status(:bad_gateway)
      expect(fan.reload).to be_fan
    end
  end
end

RSpec.describe "Fan accounts and the sales lists" do
  it "keeps fans out of the cockpit's leads" do
    fan = create(:user, onboarding: "fan")
    creator = create(:user)

    ids = LeadSignals.candidates(Time.current).map(&:id)
    expect(ids).to include(creator.id)
    expect(ids).not_to include(fan.id)
  end

  it "keeps fans out of User.creators" do
    fan = create(:user, onboarding: "fan")
    expect(User.creators).not_to include(fan)
  end
end
