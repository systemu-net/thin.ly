require "rails_helper"

# Search and #tag pages (CREATOR_PAGES.md, Phase 6): only what anyone
# could already open turns up, newest first, nothing across a block.
RSpec.describe "Search and tags", type: :request do
  include AuthHelpers

  let!(:maria) { make_poster(create(:user), handle: "maria").tap { |page| page.update!(display_name: "Maria Ortiz") } }
  let!(:demo) { make_poster(create(:user), handle: "demo").tap { |page| page.update!(display_name: "Demo Studio") } }
  let(:fan) { create(:user, onboarding: "fan") }

  describe "a tag's page" do
    it "lists posts with the tag across creators, newest first, a page at a time" do
      older = publish_post(maria, caption: "Walk cycle #Animation", at: 2.days.ago)
      newer = publish_post(demo, caption: "Spin test #animation #3d", at: 1.hour.ago)
      publish_post(maria, caption: "No tags here")

      get "/api/v1/tags/animation"
      body = response.parsed_body
      expect(body["tag"]).to eq("name" => "animation", "posts_count" => 2)
      expect(body["posts"].map { |row| [ row["handle"], row["tile"]["code"] ] }).to eq([ [ "demo", newer.code ], [ "maria", older.code ] ])
      expect(body["posts"].first).to include("display_name" => "Demo Studio")

      stub_const("Discovery::TAG_PAGE", 1)
      get "/api/v1/tags/%23Animation"
      expect(response.parsed_body["posts"].size).to eq(1)
      get "/api/v1/tags/animation", params: { cursor: response.parsed_body["next_cursor"] }
      expect(response.parsed_body["posts"].first["tile"]["code"]).to eq(older.code)
      expect(response.parsed_body["next_cursor"]).to be_nil
    end

    it "leaves out private pages, pages with posts off, and posts that aren't out" do
      publish_post(maria, caption: "Shown #art")
      publish_post(demo, caption: "Private page #art")
      demo.update!(privacy: demo.privacy.merge("is_public" => false))
      off = make_poster(create(:user), handle: "quiet")
      publish_post(off, caption: "Posts off #art")
      off.disable_feature!(:posts)
      publish_post(maria, caption: "Gone #art").archive!

      get "/api/v1/tags/art"
      expect(response.parsed_body["posts"].map { |row| row["handle"] }).to eq([ "maria" ])
      expect(response.parsed_body.dig("tag", "posts_count")).to eq(1)
    end

    it "shows a members-only post as its blur, open to its members" do
      club = make_members_creator(create(:user), handle: "club")
      tier = create_tier(club)
      publish_post(club, caption: "Behind the scenes #art", audience: "members", min_tier: tier)

      get "/api/v1/tags/art"
      expect(response.parsed_body["posts"].first["tile"]).to include("locked" => true)
      create_membership(club, member: fan, tier: tier)
      get "/api/v1/tags/art", headers: auth_headers(fan)
      expect(response.parsed_body["posts"].first["tile"]).to include("locked" => false)
    end

    it "shows nothing across a block, and has no posts for an unused tag" do
      publish_post(maria, caption: "Hello #art")
      Block.create!(blocker: maria.user, blocked: fan)
      get "/api/v1/tags/art", headers: auth_headers(fan)
      expect(response.parsed_body["posts"]).to be_empty

      get "/api/v1/tags/neverused"
      expect(response.parsed_body).to include("tag" => { "name" => "neverused", "posts_count" => 0 }, "posts" => [])
      get "/api/v1/tags/not%20a%20tag"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "search" do
    it "finds creators by @handle or name, the exact handle first, and never fans or private pages" do
      fan.profile.update!(display_name: "Maria Fan")
      private_page = make_poster(create(:user), handle: "mariana")
      private_page.update!(privacy: private_page.privacy.merge("is_public" => false))
      make_poster(create(:user), handle: "marianne").update!(display_name: "Marianne")

      get "/api/v1/search", params: { q: "maria" }
      people = response.parsed_body["people"]
      expect(people.pluck("handle")).to eq(%w[maria marianne])
      expect(people.first).to include("display_name" => "Maria Ortiz", "followers_count" => 0)

      get "/api/v1/search", params: { q: "studio" }
      expect(response.parsed_body["people"].pluck("handle")).to eq([ "demo" ])

      get "/api/v1/search", params: { q: "@dem" }
      expect(response.parsed_body).to include("tags" => [])
      expect(response.parsed_body["people"].pluck("handle")).to eq([ "demo" ])
    end

    it "finds tags by what they start with, counting only posts anyone can see" do
      publish_post(maria, caption: "#gameart #gamedev")
      publish_post(demo, caption: "#gameart")
      publish_post(demo, caption: "#gamejam")
      demo.update!(privacy: demo.privacy.merge("is_public" => false))

      get "/api/v1/search", params: { q: "#game" }
      expect(response.parsed_body).to include("people" => [])
      expect(response.parsed_body["tags"]).to eq([ { "name" => "gameart", "posts_count" => 1 }, { "name" => "gamedev", "posts_count" => 1 } ])
    end

    it "suggests the tags used most lately before anything is typed" do
      publish_post(maria, caption: "#ceramics #clay")
      publish_post(demo, caption: "#ceramics")
      publish_post(demo, caption: "#old", at: 2.months.ago)

      get "/api/v1/search"
      expect(response.parsed_body["popular_tags"]).to eq([ { "name" => "ceramics", "posts_count" => 2 }, { "name" => "clay", "posts_count" => 1 } ])
    end

    it "leaves out pages across a block, and slows down a flood" do
      Block.create!(blocker: fan, blocked: demo.user)
      get "/api/v1/search", params: { q: "demo" }, headers: auth_headers(fan)
      expect(response.parsed_body["people"]).to be_empty

      allow(RequestThrottle).to receive(:allow?).and_return(false)
      get "/api/v1/search", params: { q: "maria" }
      expect(response).to have_http_status(:too_many_requests)
    end
  end
end
