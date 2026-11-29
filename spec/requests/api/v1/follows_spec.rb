require "rails_helper"

# Following a page (CREATOR_PAGES.md §3, phase 4): who may, both counters, the
# count a page can hide, the owner's list, one notice per follower ever, and
# where a follower finds the pages they follow.
RSpec.describe "Follows", type: :request do
  include AuthHelpers

  let!(:profile) { make_poster }
  let(:creator) { profile.user }
  let(:fan) { create(:user, onboarding: "fan").tap { |user| user.profile.update!(display_name: "Anna") } }
  let(:path) { "/api/v1/profiles/maria/follow" }

  it "follows once however often it's sent, keeps both counters, and unfollows" do
    2.times { post path, headers: auth_headers(fan) }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("following" => true, "followers_count" => 1)
    expect(profile.reload.followers_count).to eq(1)
    expect(fan.profile.reload.following_count).to eq(1)

    get "/api/v1/profiles/maria", headers: auth_headers(fan)
    expect(response.parsed_body).to include("followers_count" => 1, "viewer" => { "following" => true })

    2.times { delete path, headers: auth_headers(fan) }
    expect(response.parsed_body).to eq("following" => false, "followers_count" => 0)
    expect(profile.reload.followers_count).to eq(0)
    expect(fan.profile.reload.following_count).to eq(0)
  end

  it "keeps the count to the owner when the page hides it" do
    Engagement.follow!(fan, profile)
    profile.update!(privacy: profile.privacy.merge("show_followers" => false))

    post path, headers: auth_headers(create(:user))
    expect(response.parsed_body).to eq("following" => true, "followers_count" => nil)
    get "/api/v1/profiles/maria"
    expect(response.parsed_body["followers_count"]).to be_nil
    expect(response.parsed_body).not_to have_key("viewer")

    get "/api/v1/profiles/maria", headers: auth_headers(creator)
    expect(response.parsed_body).to include("followers_count" => 2, "show_followers" => false)
    expect(response.parsed_body).not_to have_key("viewer")
  end

  describe "who may" do
    it "needs an account, and never follows your own page" do
      post path
      expect(response).to have_http_status(:unauthorized)

      post path, headers: auth_headers(creator)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq("That's your own page.")
    end

    it "can't follow a private page, but can always unfollow one" do
      Engagement.follow!(fan, profile)
      profile.update!(privacy: profile.privacy.merge("is_public" => false))

      post path, headers: auth_headers(create(:user))
      expect(response).to have_http_status(:not_found)
      delete path, headers: auth_headers(fan)
      expect(response).to have_http_status(:ok)
      expect(Follow.count).to eq(0)
    end

    it "refuses across a block, either way" do
      Block.create!(blocker: creator, blocked: fan)
      post path, headers: auth_headers(fan)
      expect(response).to have_http_status(:forbidden)

      Block.delete_all
      Block.create!(blocker: fan, blocked: creator)
      post path, headers: auth_headers(fan)
      expect(response).to have_http_status(:forbidden)
      expect(Follow.count).to eq(0)
    end

    it "has a daily limit as well as a per-minute one" do
      allow(RequestThrottle).to receive(:allow?).and_call_original
      allow(RequestThrottle).to receive(:allow?).with("social:follow:#{fan.id}:d", limit: 300, period: 86_400).and_return(false)

      post path, headers: auth_headers(fan)
      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body["error"]).to eq("That's a lot for one day. Try again tomorrow.")
    end
  end

  it "tells the creator once per follower, ever" do
    post path, headers: auth_headers(fan)
    delete path, headers: auth_headers(fan)
    post path, headers: auth_headers(fan)

    expect(creator.notifications.where(kind: "follow.new").count).to eq(1)
    get "/api/v1/notifications", headers: auth_headers(creator)
    expect(response.parsed_body["notifications"].first).to include("text" => "Anna followed you", "href" => "/@maria?followers=1")
  end

  it "lists the owner's followers, newest first, a page at a time" do
    older = create(:user)
    Engagement.follow!(older, profile)
    Follow.last.update_columns(created_at: 1.day.ago)
    Engagement.follow!(fan, profile)
    stub_const("Api::V1::FollowsController::PAGE", 1)

    get "/api/v1/profile/followers", headers: auth_headers(creator)
    first = response.parsed_body
    expect(first["count"]).to eq(2)
    expect(first["followers"].pluck("name")).to eq([ "Anna" ])
    # A fan's page is private, so it isn't linked.
    expect(first["followers"].first["href"]).to be_nil

    get "/api/v1/profile/followers", params: { cursor: first["next_cursor"] }, headers: auth_headers(creator)
    expect(response.parsed_body["followers"].pluck("handle")).to eq([ older.profile.handle ])
    expect(response.parsed_body["followers"].first["href"]).to eq("/@#{older.profile.handle}")
    expect(response.parsed_body["next_cursor"]).to be_nil

    get "/api/v1/profile/followers"
    expect(response).to have_http_status(:unauthorized)
  end

  it "puts the pages someone follows in their corner, public ones only" do
    other = make_poster(create(:user), handle: "demo")
    Engagement.follow!(fan, profile)
    Engagement.follow!(fan, other)
    other.update!(privacy: other.privacy.merge("is_public" => false))

    get "/api/v1/fan/home", headers: auth_headers(fan)
    expect(response.parsed_body["following"].pluck("handle")).to eq([ "maria" ])
  end
end
