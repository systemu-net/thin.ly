require "rails_helper"

# A person's corner (CREATOR_PAGES.md §3, phase 4): the following feed and
# their saved posts. What shows, in what order, a page at a time, and a feed
# that costs the same queries for one creator or many (systemu.net bug #6
# was a query per post).
RSpec.describe "Feed and Saved", type: :request do
  include AuthHelpers

  let(:fan) { create(:user, onboarding: "fan") }
  let(:maria) { make_poster(create(:user), handle: "maria") }
  let(:demo) { make_poster(create(:user), handle: "demo") }

  def queries_in
    count = 0
    counter = lambda do |*, payload|
      count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].start_with?("SAVEPOINT", "RELEASE")
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  describe "the following feed" do
    it "returns text posts in the feed and their previews in Saved" do
      note = publish_post(maria, caption: "Studio update #work", photos: 0)
      Engagement.follow!(fan, maria)
      Engagement.save!(note, fan)

      get "/api/v1/feed", headers: auth_headers(fan)
      expect(response.parsed_body["posts"].sole).to include("caption" => note.caption, "photos" => [])
      get "/api/v1/saved", headers: auth_headers(fan)
      expect(response.parsed_body["posts"].sole["tile"]).to include("text_preview" => note.caption, "cover" => nil)
    end

    it "shows new posts from followed creators, newest first, with this person's own state" do
      old = publish_post(maria, caption: "Older", at: 2.days.ago)
      new = publish_post(demo, caption: "Newer", at: 1.hour.ago)
      publish_post(make_poster(create(:user), handle: "stranger"), caption: "Not followed")
      Engagement.follow!(fan, maria)
      Engagement.follow!(fan, demo)
      Engagement.like!(new, fan)

      get "/api/v1/feed", headers: auth_headers(fan)
      posts = response.parsed_body["posts"]
      expect(posts.pluck("code")).to eq([ new.code, old.code ])
      expect(posts.first).to include("likes_count" => 1, "viewer" => { "liked" => true, "reaction" => "heart", "saved" => false, "following" => true, "owner" => false })
      expect(posts.first["reaction_counts"]).to eq("heart" => 1)
      expect(posts.first["author"]).to include("handle" => "demo")
      expect(posts.first.dig("comments", "rule")).to eq("open")
      expect(response.parsed_body["following"]).to eq(2)
    end

    it "pages by cursor" do
      3.times { |number| publish_post(maria, caption: "Post #{number}", at: number.hours.ago) }
      Engagement.follow!(fan, maria)
      stub_const("Api::V1::FeedController::PAGE", 2)

      get "/api/v1/feed", headers: auth_headers(fan)
      expect(response.parsed_body["posts"].pluck("caption")).to eq([ "Post 0", "Post 1" ])
      get "/api/v1/feed", params: { cursor: response.parsed_body["next_cursor"] }, headers: auth_headers(fan)
      expect(response.parsed_body["posts"].pluck("caption")).to eq([ "Post 2" ])
      expect(response.parsed_body["next_cursor"]).to be_nil
    end

    it "leaves out private pages and pages with posts off, and brings in pages they're a member of" do
      publish_post(maria, caption: "Private now")
      Engagement.follow!(fan, maria)
      maria.update!(privacy: maria.privacy.merge("is_public" => false))
      publish_post(demo, caption: "Posts off")
      Engagement.follow!(fan, demo)
      demo.disable_feature!(:posts)

      members = make_members_creator(create(:user), handle: "club")
      tier = create_tier(members)
      publish_post(members, caption: "For members", audience: "members", min_tier: tier)
      create_membership(members, member: fan, tier: tier)

      get "/api/v1/feed", headers: auth_headers(fan)
      expect(response.parsed_body["posts"].map { |post| [ post["caption"], post["locked"] ] }).to eq([ [ "For members", false ] ])
    end

    it "shows a members-only post a follower can't open as its blur" do
      members = make_members_creator(create(:user), handle: "club")
      tier = create_tier(members, benefits: [ "Studio visits" ])
      publish_post(members, caption: "Secret", audience: "members", min_tier: tier, public_preview: "Studio tour")
      Engagement.follow!(fan, members)

      get "/api/v1/feed", headers: auth_headers(fan)
      post = response.parsed_body["posts"].first
      expect(post).to include("locked" => true, "caption" => nil, "public_preview" => "Studio tour")
      expect(post["join"]).to include("tier_id" => tier.id, "benefits" => [ "Studio visits" ])
      expect(post["photos"].first["src"]).to be_nil
      expect(post.dig("comments", "rule")).to eq("locked")
    end

    it "batches all-member offers while keeping each creator's own price" do
      viewer = create(:user, onboarding: "fan")
      follow_creator = lambda do |n|
        profile = make_members_creator(create(:user), handle: "club#{n}")
        create_tier(profile, price_cents: 500 + n)
        publish_post(profile, photos: 0, audience: "members")
        Engagement.follow!(viewer, profile)
      end
      follow_creator.call(1)
      get "/api/v1/feed", headers: auth_headers(viewer)
      solo = queries_in { get "/api/v1/feed", headers: auth_headers(viewer) }
      follow_creator.call(2)
      follow_creator.call(3)
      many = queries_in { get "/api/v1/feed", headers: auth_headers(viewer) }
      expect(response.parsed_body["posts"].map { |row| row.dig("join", "price_cents") }).to match_array([ 501, 502, 503 ])
      expect(many).to eq(solo)
    end

    it "costs the same queries for one creator as for five" do
      one = make_poster(create(:user), handle: "solo")
      5.times { |number| publish_post(one, caption: "Solo #{number}") }
      viewer = create(:user, onboarding: "fan")
      Engagement.follow!(viewer, one)
      get "/api/v1/feed", headers: auth_headers(viewer)
      solo = queries_in { get "/api/v1/feed", headers: auth_headers(viewer) }

      crowd = create(:user, onboarding: "fan")
      5.times do |number|
        page = make_poster(create(:user), handle: "creator#{number}")
        publish_post(page, caption: "From #{number}")
        Engagement.follow!(crowd, page)
      end
      get "/api/v1/feed", headers: auth_headers(crowd)
      many = queries_in { get "/api/v1/feed", headers: auth_headers(crowd) }

      expect(response.parsed_body["posts"].size).to eq(5)
      expect(many).to eq(solo)
    end

    it "brings each creator's Support card, as their page has it, to support from the feed" do
      enable_support_payments
      page = make_creator_ready(maria.user, goal_title: "A new kiln", goal_amount_cents: 20_000)
      create_paid_support(page, amount_cents: 1_500)
      mine = publish_post(maria, caption: "Glaze test")
      theirs = publish_post(demo, caption: "Not taking support")
      Engagement.follow!(fan, maria)
      Engagement.follow!(fan, demo)

      get "/api/v1/feed", headers: auth_headers(fan)

      posts = response.parsed_body["posts"].index_by { |post| post["code"] }
      card = posts.dig(mine.code, "author", "support")
      expect(card).to eq(SupportPayments::PublicBlock.card(Profile.find(maria.id)).as_json)
      expect(card).to include("supporters_count" => 1, "goal" => include("raised_cents" => 1_500))
      expect(posts.dig(theirs.code, "author")).to include("support" => nil)
    end

    it "costs the same queries for one creator taking support as for five" do
      enable_support_payments
      one = make_poster(create(:user), handle: "solo")
      create_paid_support(make_creator_ready(one.user, goal_title: "Lights", goal_amount_cents: 9_000))
      5.times { |number| publish_post(one, caption: "Solo #{number}") }
      viewer = create(:user, onboarding: "fan")
      Engagement.follow!(viewer, one)
      get "/api/v1/feed", headers: auth_headers(viewer)
      solo = queries_in { get "/api/v1/feed", headers: auth_headers(viewer) }

      crowd = create(:user, onboarding: "fan")
      5.times do |number|
        page = make_poster(create(:user), handle: "creator#{number}")
        create_paid_support(make_creator_ready(page.user, goal_title: "Goal #{number}", goal_amount_cents: 9_000))
        publish_post(page, caption: "From #{number}")
        Engagement.follow!(crowd, page)
      end
      get "/api/v1/feed", headers: auth_headers(crowd)
      many = queries_in { get "/api/v1/feed", headers: auth_headers(crowd) }

      expect(response.parsed_body["posts"].pluck("author").pluck("support")).to all(include("goal" => include("raised_cents" => 1_500)))
      expect(many).to eq(solo)
    end

    it "needs an account" do
      get "/api/v1/feed"
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "Saved" do
    it "lists saved posts, newest save first, and drops what's out of sight" do
      kept = publish_post(maria, caption: "Kept")
      demo.update!(display_name: "Demo")
      later = publish_post(demo, caption: "Later")
      archived = publish_post(maria, caption: "Archived")
      Engagement.save!(kept, fan)
      Engagement.save!(archived, fan)
      Engagement.save!(later, fan)
      archived.archive!

      get "/api/v1/saved", headers: auth_headers(fan)
      rows = response.parsed_body["posts"]
      expect(rows.map { |row| row["tile"]["code"] }).to eq([ later.code, kept.code ])
      expect(rows.first).to include("handle" => "demo", "display_name" => "Demo")

      demo.update!(privacy: demo.privacy.merge("is_public" => false))
      get "/api/v1/saved", headers: auth_headers(fan)
      expect(response.parsed_body["posts"].map { |row| row["tile"]["code"] }).to eq([ kept.code ])
    end

    it "shows a members-only post they can no longer open as locked" do
      members = make_members_creator(create(:user), handle: "club")
      tier = create_tier(members)
      secret = publish_post(members, caption: "Secret", audience: "members", min_tier: tier)
      membership = create_membership(members, member: fan, tier: tier)
      Engagement.save!(secret, fan)
      membership.update!(status: "canceled")

      get "/api/v1/saved", headers: auth_headers(fan)
      tile = response.parsed_body["posts"].first["tile"]
      expect(tile).to include("locked" => true)
      expect(tile.dig("cover", "src")).to be_nil
    end
  end
end
