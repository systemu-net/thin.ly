require "rails_helper"

# The cap on posts waiting to go out (CREATOR_PAGES.md, posts calendar): 10 at
# a time on Free, none on paid plans. Posting now, drafts and moving a post
# that's already waiting are never limited, and a downgrade leaves what's
# already scheduled where it is.
RSpec.describe "The cap on scheduled posts", type: :request do
  include AuthHelpers

  let(:profile) { make_poster }
  let(:creator) { profile.user }

  def schedule_post(owner, at)
    post_record = owner.posts.create!(user: owner.user, caption: "Soon")
    ready_photo(owner.user, post: post_record, position: 0)
    post_record.update_columns(photos_count: 1)
    post_record.photos.reset
    post_record.schedule!(at)
  end

  def compose(as:, **params)
    post "/api/v1/posts", params: params, headers: auth_headers(as), as: :json
    response.parsed_body
  end

  def change(post_record, as:, **params)
    patch "/api/v1/posts/#{post_record.id}", params: params, headers: auth_headers(as), as: :json
    response.parsed_body
  end

  it "keeps 10 posts waiting on Free, and says what to do about the 11th" do
    waiting = Array.new(10) { |n| schedule_post(profile, (n + 1).days.from_now) }

    body = compose(as: creator, photo_ids: [ ready_photo(creator).id ], status: "scheduled", scheduled_at: 20.days.from_now.iso8601)
    expect(response).to have_http_status(:unprocessable_content)
    expect(body["error"]).to eq(
      "Free schedules up to 10 posts at a time, and you have 10 waiting to go out. " \
      "Post this one now or keep it as a draft, or upgrade to Creator to schedule as many as you like."
    )
    expect(profile.posts.count).to eq(10)

    draft = profile.posts.create!(user: creator, caption: "Later")
    ready_photo(creator, post: draft, position: 0)
    draft.update_columns(photos_count: 1)
    change(draft, as: creator, status: "scheduled", scheduled_at: 20.days.from_now.iso8601)
    expect(response).to have_http_status(:unprocessable_content)
    expect(draft.reload).to be_draft

    # Moving a post that's already waiting takes no new place.
    change(waiting.first, as: creator, status: "scheduled", scheduled_at: 25.days.from_now.iso8601)
    expect(response).to have_http_status(:ok)

    # Posting now is never limited.
    compose(as: creator, photo_ids: [ ready_photo(creator).id ], status: "published")
    expect(response).to have_http_status(:created)

    # Once one goes out, there's room again.
    waiting.last.publish!
    change(draft, as: creator, status: "scheduled", scheduled_at: 20.days.from_now.iso8601)
    expect(response).to have_http_status(:ok)
    expect(draft.reload).to be_scheduled
  end

  it "has no cap on a paid plan, and says so among what the plan gives" do
    paid = make_poster(paying_customer(plan: "creator"), handle: "paid")
    10.times { |n| schedule_post(paid, (n + 1).days.from_now) }

    compose(as: paid.user, photo_ids: [ ready_photo(paid.user).id ], status: "scheduled", scheduled_at: 20.days.from_now.iso8601)

    expect(response).to have_http_status(:created)
    expect(paid.posts.where(status: "scheduled").count).to eq(11)
    expect(PlanEntitlements.paid_perks(paid.user)).to include("as many scheduled posts as you like (Free has 10 at a time)")
  end

  it "leaves posts already waiting where they are after a downgrade" do
    user = paying_customer(plan: "creator")
    paid = make_poster(user, handle: "paid")
    waiting = Array.new(12) { |n| schedule_post(paid, (n + 1).days.from_now) }

    user.plan.update!(name: "Free")
    expect(PlanEntitlements.tier(user.reload)).to eq("free")

    change(waiting.first, as: user, status: "scheduled", scheduled_at: 30.days.from_now.iso8601)
    expect(response).to have_http_status(:ok)

    body = compose(as: user, photo_ids: [ ready_photo(user).id ], status: "scheduled", scheduled_at: 20.days.from_now.iso8601)
    expect(response).to have_http_status(:unprocessable_content)
    expect(body["error"]).to include("you have 12 waiting to go out")
    expect(paid.posts.where(status: "scheduled").count).to eq(12)
  end

  it "tells the app the cap and how many are waiting" do
    3.times { |n| schedule_post(profile, (n + 1).days.from_now) }

    get "/api/v1/current_user", headers: auth_headers(creator)
    expect(response.parsed_body.dig("user", "plan", "features")).to include({ "name" => "scheduled_posts", "limit" => 10, "used" => 3 })

    get "/api/v1/current_user", headers: auth_headers(paying_customer(plan: "influencer"))
    expect(response.parsed_body.dig("user", "plan", "features")).to include({ "name" => "scheduled_posts", "limit" => nil, "used" => 0 })
  end
end
