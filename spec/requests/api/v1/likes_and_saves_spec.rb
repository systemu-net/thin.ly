require "rails_helper"

# Liking and saving posts (CREATOR_PAGES.md §1, phase 4): who may, counts a
# double tap can't push up twice, what the post then says about this visitor,
# and the one grouped notice per post.
RSpec.describe "Likes and saves", type: :request do
  include AuthHelpers

  let(:profile) { make_poster }
  let(:creator) { profile.user }
  let(:fan) { create(:user, onboarding: "fan") }
  let!(:photo_post) { publish_post(profile, caption: "Night walk") }
  let(:path) { "/api/v1/profiles/maria/posts/#{photo_post.code}" }

  def named(name)
    create(:user, onboarding: "fan").tap { |user| user.profile.update!(display_name: name) }
  end

  it "likes once however often it's sent, and takes it back" do
    2.times { post "#{path}/like", headers: auth_headers(fan) }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("liked" => true, "likes_count" => 1, "reaction" => "heart", "reaction_counts" => { "heart" => 1 })
    expect(photo_post.reload.likes_count).to eq(1)

    get path, headers: auth_headers(fan)
    expect(response.parsed_body["post"]).to include(
      "likes_count" => 1, "comments_count" => 0,
      "viewer" => { "liked" => true, "reaction" => "heart", "saved" => false, "following" => false, "owner" => false },
      "comments" => { "mode" => "everyone", "rule" => "open" }
    )
    get path, headers: auth_headers(creator)
    expect(response.parsed_body.dig("post", "viewer", "owner")).to be(true)

    2.times { delete "#{path}/like", headers: auth_headers(fan) }
    expect(response.parsed_body).to include("liked" => false, "likes_count" => 0, "reaction" => nil, "reaction_counts" => {})
    expect(photo_post.reload.likes_count).to eq(0)
  end

  it "switches reactions without adding likes, duplicate notices or revealing viewer choices" do
    post "#{path}/like", params: { reaction: "thumbs_up" }, headers: auth_headers(fan), as: :json
    expect(response.parsed_body).to include("reaction_counts" => { "thumbs_up" => 1 })
    creator.notifications.update_all(read_at: Time.current)
    %w[heart smile laugh wow fire fire].each do |reaction|
      post "#{path}/like", params: { reaction: reaction }, headers: auth_headers(fan), as: :json
      expect(response.parsed_body).to include("likes_count" => 1, "reaction" => reaction, "reaction_counts" => { reaction => 1 })
    end
    post "#{path}/like", headers: auth_headers(fan)
    expect(response.parsed_body["reaction"]).to eq("fire")
    expect(creator.notifications.unread.count).to eq(0)
    expect(photo_post.reload.likes_count).to eq(1)

    Engagement.like!(photo_post, creator)
    get path, headers: auth_headers(fan)
    expect(response.parsed_body.dig("post", "viewer", "reaction")).to eq("fire")
    get "/api/v1/profiles/maria/posts", headers: auth_headers(creator)
    expect(response.parsed_body["posts"].sole).to include("viewer_reaction" => "heart", "reaction_counts" => { "heart" => 1, "fire" => 1 })
    get "/api/v1/profiles/maria"
    expect(response.parsed_body.dig("grid", "posts").sole).to include("viewer_reaction" => nil, "likes_count" => 2)

    delete "#{path}/like", headers: auth_headers(fan)
    expect(response.parsed_body).to include("reaction_counts" => { "heart" => 1 }, "likes_count" => 1, "reaction" => nil)
  end

  it "rejects invalid reactions without modifying an existing like" do
    Engagement.like!(photo_post, fan)
    [ nil, "unknown", [ "smile" ] ].each do |invalid|
      post "#{path}/like", params: { reaction: invalid }, headers: auth_headers(fan), as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end
    expect(photo_post.likes.sole.reaction).to eq("heart")
  end

  it "shows counts to everyone and leaves out the viewer block when signed out" do
    Engagement.like!(photo_post, fan)

    get path
    expect(response.parsed_body["post"]).to include("likes_count" => 1, "viewer" => nil)
    expect(response.parsed_body.dig("post", "comments", "rule")).to eq("sign_in")

    get "/api/v1/profiles/maria/posts"
    expect(response.parsed_body["posts"].first).to include("likes_count" => 1, "comments_count" => 0)
  end

  it "saves privately: only the creator sees how many" do
    2.times { post "#{path}/save", headers: auth_headers(fan) }
    expect(response.parsed_body).to eq("saved" => true)
    expect(photo_post.reload.saves_count).to eq(1)

    get path, headers: auth_headers(fan)
    expect(response.parsed_body.dig("post", "viewer", "saved")).to be(true)
    expect(response.parsed_body["post"]).not_to have_key("saves_count")

    get "/api/v1/posts", headers: auth_headers(creator)
    expect(response.parsed_body["posts"].first["stats"]).to include("saves" => 1, "likes" => 0)

    delete "#{path}/save", headers: auth_headers(fan)
    expect(response.parsed_body).to eq("saved" => false)
    expect(photo_post.reload.saves_count).to eq(0)
  end

  describe "who may" do
    it "needs an account" do
      post "#{path}/like"
      expect(response).to have_http_status(:unauthorized)
      post "#{path}/save"
      expect(response).to have_http_status(:unauthorized)
      expect(PostLike.count + PostSave.count).to eq(0)
    end

    it "lets the creator like their own post without telling them" do
      post "#{path}/like", headers: auth_headers(creator)
      expect(response.parsed_body).to include("liked" => true, "likes_count" => 1, "reaction" => "heart", "reaction_counts" => { "heart" => 1 })
      expect(Notification.where(kind: "post.liked")).to be_empty
    end

    it "refuses across a block, whichever side made it, without saying who blocked whom" do
      Block.create!(blocker: creator, blocked: fan)
      post "#{path}/like", headers: auth_headers(fan)
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to eq("You can't do that on this post.")

      Block.delete_all
      Block.create!(blocker: fan, blocked: creator)
      post "#{path}/save", headers: auth_headers(fan)
      expect(response).to have_http_status(:forbidden)
      get path, headers: auth_headers(fan)
      expect(response.parsed_body.dig("post", "comments", "rule")).to eq("closed")

      # Taking something back is always allowed.
      delete "#{path}/like", headers: auth_headers(fan)
      expect(response).to have_http_status(:ok)
    end

    it "keeps members-only posts to the members who reach their tier, and the creator" do
      members = make_members_creator(create(:user), handle: "demo")
      tier = create_tier(members, price_cents: 500)
      locked = publish_post(members, caption: "For members", audience: "members", min_tier: tier)
      locked_path = "/api/v1/profiles/demo/posts/#{locked.code}"

      Engagement.like!(locked, members.user, reaction: "wow")
      get locked_path, headers: auth_headers(fan)
      expect(response.parsed_body.dig("post", "reaction_counts")).to be_nil
      get "/api/v1/profiles/demo/posts", headers: auth_headers(fan)
      expect(response.parsed_body["posts"].sole).not_to have_key("reaction_counts")
      post "#{locked_path}/like", params: { reaction: "wow" }, headers: auth_headers(fan)
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to eq("This post is for members.")

      membership = create_membership(members, member: fan, tier: tier)
      post "#{locked_path}/like", headers: auth_headers(fan)
      expect(response).to have_http_status(:ok)
      post "#{locked_path}/like", headers: auth_headers(members.user)
      expect(response.parsed_body["likes_count"]).to eq(2)

      membership.update!(status: "canceled")
      2.times do
        delete "#{locked_path}/like", headers: auth_headers(fan)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include("liked" => false, "likes_count" => 1, "reaction" => nil)
        expect(response.parsed_body).not_to have_key("reaction_counts")
      end
      expect(locked.likes.sole.user_id).to eq(members.user_id)
    end

    it "finds nothing on a private page, with posts switched off, or for a post that isn't out" do
      archived = publish_post(profile, caption: "Gone")
      archived.archive!
      post "/api/v1/profiles/maria/posts/#{archived.code}/like", headers: auth_headers(fan)
      expect(response).to have_http_status(:not_found)

      profile.disable_feature!(:posts)
      post "#{path}/like", headers: auth_headers(fan)
      expect(response).to have_http_status(:not_found)

      profile.enable_feature!(:posts)
      profile.update!(privacy: profile.privacy.merge("is_public" => false))
      post "#{path}/save", headers: auth_headers(fan)
      expect(response).to have_http_status(:not_found)
    end

    it "never takes the person from the request (systemu.net bug #1)" do
      other = create(:user)
      post "#{path}/like", params: { user_id: other.id }, headers: auth_headers(fan), as: :json
      expect(PostLike.pluck(:user_id)).to eq([ fan.id ])
    end

    it "takes no likes from API keys" do
      key = ApiKey.generate!(user: fan, name: "script")
      post "#{path}/like", headers: { "Authorization" => "Bearer #{key.plaintext}" }
      expect(response).to have_http_status(:forbidden)
      expect(PostLike.count).to eq(0)
    end

    it "slows down someone liking too fast" do
      allow(RequestThrottle).to receive(:allow?).and_call_original
      allow(RequestThrottle).to receive(:allow?).with("social:like:#{fan.id}:m", limit: 60, period: 60).and_return(false)

      post "#{path}/like", headers: auth_headers(fan)
      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body["error"]).to eq("You're doing that a lot. Try again in a minute.")
      expect(PostLike.count).to eq(0)
    end
  end

  describe "the notice" do
    it "is one per post, back on top and unread with each new like" do
      ben = named("Ben")
      anna = named("Anna")
      post "#{path}/like", headers: auth_headers(ben)
      creator.notifications.update_all(read_at: Time.current, created_at: 2.hours.ago)
      post "#{path}/like", headers: auth_headers(anna)

      expect(creator.notifications.where(kind: "post.liked").count).to eq(1)
      get "/api/v1/notifications", headers: auth_headers(creator)
      expect(response.parsed_body["notifications"].first).to include(
        "kind" => "post.liked", "text" => "Anna and 1 other liked your post", "href" => "/@maria/p/#{photo_post.code}", "read" => false
      )
      get "/api/v1/notifications/unread", headers: auth_headers(creator)
      expect(response.parsed_body).to eq("unread" => 1)
    end

    it "doesn't ring again when the same person likes, unlikes and likes" do
      post "#{path}/like", headers: auth_headers(fan)
      creator.notifications.update_all(read_at: Time.current)
      delete "#{path}/like", headers: auth_headers(fan)
      post "#{path}/like", headers: auth_headers(fan)
      expect(creator.notifications.unread.count).to eq(0)
    end

    it "goes with the post" do
      post "#{path}/like", headers: auth_headers(fan)
      expect { photo_post.destroy! }.to change { Notification.where(kind: "post.liked").count }.from(1).to(0)
      expect(PostLike.count).to eq(0)
    end
  end
end
