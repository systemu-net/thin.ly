require "rails_helper"

# The creator's side of posts (CREATOR_PAGES.md §2, phase 2): the composer and
# the posts manager. Every endpoint gets the authorization matrix (§4: "no
# user_id from the client, ever").
RSpec.describe "Posts (studio)", type: :request do
  include AuthHelpers

  let(:profile) { make_poster }
  let(:creator) { profile.user }

  def compose(as: creator, **params)
    post "/api/v1/posts", params: params, headers: auth_headers(as), as: :json
    response.parsed_body
  end

  def change(post_record, as: creator, **params)
    patch "/api/v1/posts/#{post_record.id}", params: params, headers: auth_headers(as), as: :json
    response.parsed_body
  end

  describe "who can use it" do
    it "asks for a sign-in, and needs posts switched on for the page" do
      get "/api/v1/posts"
      expect(response).to have_http_status(:unauthorized)

      stranger = create(:user)
      get "/api/v1/posts", headers: auth_headers(stranger)
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include("aren't switched on")

      fan = create(:user, onboarding: "fan")
      fan.profile.enable_feature!(:posts)
      get "/api/v1/posts", headers: auth_headers(fan)
      expect(response).to have_http_status(:forbidden)

      get "/api/v1/posts", headers: auth_headers(creator)
      expect(response).to have_http_status(:ok)
    end

    it "switches on for everyone with CREATOR_FEATURES" do
      someone = create(:user)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("CREATOR_FEATURES").and_return("posts")

      get "/api/v1/posts", headers: auth_headers(someone)

      expect(response).to have_http_status(:ok)
    end

    it "never reaches another creator's post, by any id" do
      other = make_poster(create(:user), handle: "lena")
      theirs = publish_post(other)

      [ -> { get "/api/v1/posts/#{theirs.id}", headers: auth_headers(creator) },
        -> { patch "/api/v1/posts/#{theirs.id}", params: { caption: "mine now" }, headers: auth_headers(creator), as: :json },
        -> { delete "/api/v1/posts/#{theirs.id}", headers: auth_headers(creator) } ].each do |request|
        request.call
        expect(response).to have_http_status(:not_found)
      end
      expect(theirs.reload.caption).to eq("A photo")
    end
  end

  describe "composing" do
    it "makes a draft with the photos in order and their alt text" do
      first = ready_photo(creator)
      second = ready_photo(creator)

      body = compose(caption: "Two cups", photo_ids: [ second.id, first.id ],
                     alt_texts: { first.id.to_s => "A white cup", second.id.to_s => "A blue cup" }, aspect: "1:1")

      expect(response).to have_http_status(:created)
      expect(body.dig("post", "status")).to eq("draft")
      expect(body.dig("post", "code")).to be_nil
      expect(body.dig("post", "photos").map { |photo| [ photo["id"], photo["alt_text"] ] })
        .to eq([ [ second.id, "A blue cup" ], [ first.id, "A white cup" ] ])
      expect(Post.last).to have_attributes(aspect: "1:1", photos_count: 2, user: creator, profile: profile)
    end

    it "won't take someone else's photo, or one already in another post" do
      theirs = ready_photo(create(:user))
      compose(photo_ids: [ theirs.id ])
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("isn't yours")
      expect(theirs.reload.post_id).to be_nil

      used = publish_post(profile).photos.first
      compose(photo_ids: [ used.id ])
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "publishes at once, with a short link and the page address" do
      photo = ready_photo(creator)

      body = compose(caption: "Hello #World", photo_ids: [ photo.id ], status: "published", ask_for_support: true)

      expect(response).to have_http_status(:created)
      post_json = body["post"]
      expect(post_json["status"]).to eq("published")
      expect(post_json["url"]).to eq("#{profile.public_url}/p/#{post_json['code']}")
      expect(post_json["short_url"]).to end_with("/#{post_json['code']}")
      expect(post_json["ask_for_support"]).to be(true)
      expect(Post.last.tags.pluck(:name)).to eq([ "world" ])
    end

    it "explains why a post can't go out yet" do
      photo = ready_photo(creator, status: "processing")

      compose(photo_ids: [ photo.id ], status: "published")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("still being prepared")
      expect(Post.count).to eq(0)
    end

    it "schedules for later, and the minute job publishes it when it's due" do
      body = compose(photo_ids: [ ready_photo(creator).id ], status: "scheduled", scheduled_at: 1.hour.from_now.iso8601)
      expect(body.dig("post", "status")).to eq("scheduled")
      expect(body.dig("post", "code")).to be_present

      compose(photo_ids: [ ready_photo(creator).id ], status: "scheduled", scheduled_at: 1.hour.ago.iso8601)
      expect(response).to have_http_status(:unprocessable_content)

      travel 2.hours do
        PublishDuePostsJob.new.perform
      end
      expect(Post.find(body.dig("post", "id"))).to be_published
    end

    it "sends a scheduled post that can't go out back to drafts, with a notice" do
      photo = ready_photo(creator)
      body = compose(photo_ids: [ photo.id ], status: "scheduled", scheduled_at: 1.hour.from_now.iso8601)
      photo.update!(status: "held")

      travel 2.hours do
        PublishDuePostsJob.new.perform
      end

      scheduled = Post.find(body.dig("post", "id"))
      expect(scheduled).to be_draft
      notice = Notification.find_by(recipient: creator, kind: "post.not_published")
      expect(notice.data["reason"]).to include("waiting for a review")
    end
  end

  describe "managing" do
    it "edits, reorders and drops photos; dropped photos are deleted" do
      post_record = publish_post(profile, photos: 3)
      keep_a, gone, keep_b = post_record.photos.to_a
      allow(MediaStorage.backend).to receive(:delete)

      body = change(post_record, caption: "Edited", photo_ids: [ keep_b.id, keep_a.id ])

      expect(response).to have_http_status(:ok)
      expect(body.dig("post", "photos").pluck("id")).to eq([ keep_b.id, keep_a.id ])
      expect(MediaAsset.exists?(gone.id)).to be(false)
      expect(post_record.reload.photos_count).to eq(2)
    end

    it "publishes and edits text without storage but rejects an empty edit" do
      allow(MediaStorage).to receive(:configured?).and_return(false)
      expect(MediaStorage).not_to receive(:backend)
      data = compose(caption: "Hello #World", photo_ids: [], status: "published").fetch("post")
      expect(data).to include("photos" => [], "status" => "published")
      record = Post.find(data.fetch("id"))
      expect(record.tags.pluck(:name)).to eq([ "world" ])
      change(record, caption: "Edited")
      expect(response).to have_http_status(:ok)
      change(record, caption: " \n\t")
      expect(response).to have_http_status(:unprocessable_content)
      expect(record.reload.caption).to eq("Edited")
    end

    it "schedules a text draft and publishes it when due" do
      draft = compose(caption: "Later", status: "draft").fetch("post")
      record = Post.find(draft.fetch("id"))
      change(record, status: "scheduled", scheduled_at: 1.hour.from_now.iso8601)
      expect(record.reload).to be_scheduled
      travel 2.hours do
        PublishDuePostsJob.new.perform
        expect(record.reload).to be_published
      end
    end

    it "only removes the last photo when the post still has text" do
      post_record = publish_post(profile, caption: nil)

      delete "/api/v1/media/#{post_record.photos.first.id}", headers: auth_headers(creator)
      expect(response).to have_http_status(:unprocessable_content)

      change(post_record, photo_ids: [])

      expect(response).to have_http_status(:unprocessable_content)
      expect(post_record.reload.photos.count).to eq(1)

      change(post_record, photo_ids: [], caption: "Now just words")
      expect(response).to have_http_status(:ok)
      expect(post_record.reload.photos).to be_empty
      expect(post_record.photos_count).to eq(0)
    end

    it "pins up to three, archives and restores" do
      posts = Array.new(4) { publish_post(profile) }
      posts.first(3).each { |p| change(p, pinned: true) }

      change(posts.last, pinned: true)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("up to 3")

      change(posts.first, status: "archived")
      expect(posts.first.reload).to have_attributes(status: "archived", pinned_at: nil)

      change(posts.first, status: "published")
      expect(posts.first.reload).to be_published
    end

    it "lists posts by status with what each one brought" do
      enable_support_payments
      page = make_creator_ready(creator)
      post_record = publish_post(profile)
      create_paid_support(page, post: post_record, amount_cents: 1_500)
      PostDailyStat.add_view!(post_record, unique_viewers: 1)
      PostDailyStat.add_view!(post_record, unique_viewers: 1) # the same visitor again
      post_record.link.update_column(:clicks_count, 7)
      profile.posts.create!(user: creator)

      get "/api/v1/posts", headers: auth_headers(creator)

      body = response.parsed_body
      expect(body["counts"]).to include("published" => 1, "draft" => 1, "scheduled" => 0, "archived" => 0)
      expect(body["posts"].first["stats"]).to eq(
        "views" => 2, "unique_viewers" => 1, "clicks" => 7, "supporters" => 1, "revenue_cents" => 1_500,
        "likes" => 0, "comments" => 0, "saves" => 0
      )

      get "/api/v1/posts?status=draft", headers: auth_headers(creator)
      expect(response.parsed_body["posts"].size).to eq(1)
    end

    it "looks the creator's own posts up by code, with their numbers, for the tiles on their page" do
      mine = publish_post(profile)
      PostDailyStat.add_view!(mine, unique_viewers: 1)
      theirs = publish_post(make_poster(create(:user), handle: "lena"))

      get "/api/v1/posts/lookup", params: { codes: "#{mine.code},#{theirs.code},nope" }, headers: auth_headers(creator)

      body = response.parsed_body
      expect(body["posts"].pluck("code")).to eq([ mine.code ])
      expect(body["posts"].first["stats"]).to include("views" => 1)
      expect(body["counts"]).to include("published" => 1)

      get "/api/v1/posts/lookup", params: { codes: Array.new(80) { |i| "c#{i}" }.join(",") }, headers: auth_headers(creator)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["posts"]).to eq([])

      profile.disable_feature!(:posts)
      get "/api/v1/posts/lookup", params: { codes: mine.code }, headers: auth_headers(creator)
      expect(response).to have_http_status(:forbidden)
    end

    it "deletes a post" do
      post_record = publish_post(profile)
      allow(MediaStorage.backend).to receive(:delete)

      delete "/api/v1/posts/#{post_record.id}", headers: auth_headers(creator)

      expect(response).to have_http_status(:no_content)
      expect(Post.exists?(post_record.id)).to be(false)
    end
  end

  describe "the calendar" do
    def calendar(from:, to:, as: creator)
      get "/api/v1/posts/calendar", params: { from: from&.iso8601, to: to&.iso8601 }, headers: auth_headers(as)
      response.parsed_body
    end

    def schedule_post(at, caption: "Soon")
      post_record = profile.posts.create!(user: creator, caption: caption)
      ready_photo(creator, post: post_record, position: 0)
      post_record.update_columns(photos_count: 1)
      post_record.photos.reset
      post_record.schedule!(at)
    end

    def queries_in
      count = 0
      counter = lambda do |*, payload|
        count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:sql].start_with?("SAVEPOINT", "RELEASE")
      end
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end

    let(:november) { Time.utc(2026, 11, 1) }
    let(:december) { Time.utc(2026, 12, 1) }

    it "puts what went out on the day it went out, and what's waiting on the day it goes out" do
      travel_to Time.utc(2026, 11, 15, 12) do
        first = publish_post(profile, caption: "On the first", at: november)
        out = publish_post(profile, caption: "Kiln day", at: Time.utc(2026, 11, 3, 15))
        taken_down = publish_post(profile, caption: "Taken down", at: Time.utc(2026, 11, 5, 9))
        taken_down.archive!
        soon = schedule_post(Time.utc(2026, 11, 20, 9))
        profile.posts.create!(user: creator, caption: "A draft has no day")
        publish_post(profile, caption: "October", at: Time.utc(2026, 10, 31, 23, 59))
        publish_post(profile, caption: "December", at: december)
        publish_post(make_poster(create(:user), handle: "lena"), at: Time.utc(2026, 11, 3, 16))

        body = calendar(from: november, to: december)

        expect(response).to have_http_status(:ok)
        expect(body["posts"].pluck("code")).to eq([ first.code, out.code, taken_down.code, soon.code ])
        expect(body["posts"].pluck("status")).to eq(%w[published published archived scheduled])
        expect(body["posts"].last).to include("at" => "2026-11-20T09:00:00Z", "caption" => "Soon", "photos_count" => 1)
        expect(body["posts"].second["cover"]).to include("src" => end_with("grid.webp"), "alt" => "Photo 1 of 1 by @maria")
        expect(body["posts"].second["stats"]).to include("views" => 0, "likes" => 0)
        expect(body["counts"]).to include("draft" => 1, "scheduled" => 1, "archived" => 1)
      end
    end

    it "takes a post dragged to another day, or a draft dropped on one, through the usual update" do
      travel_to Time.utc(2026, 11, 15, 12) do
        soon = schedule_post(Time.utc(2026, 11, 20, 9))
        change(soon, status: "scheduled", scheduled_at: "2026-11-24T09:00:00.000Z")
        expect(soon.reload.scheduled_at).to eq(Time.utc(2026, 11, 24, 9))

        draft = profile.posts.create!(user: creator, caption: "Later")
        ready_photo(creator, post: draft, position: 0)
        draft.update_columns(photos_count: 1)
        change(draft, status: "scheduled", scheduled_at: "2026-11-25T09:00:00.000Z")
        expect(draft.reload).to have_attributes(status: "scheduled", scheduled_at: Time.utc(2026, 11, 25, 9))

        body = calendar(from: november, to: december)
        expect(body["posts"].map { |item| item.values_at("code", "at") })
          .to eq([ [ soon.code, "2026-11-24T09:00:00Z" ], [ draft.code, "2026-11-25T09:00:00Z" ] ])

        # A day that's gone, or a draft with no content, says why.
        change(soon, status: "scheduled", scheduled_at: "2026-11-10T09:00:00.000Z")
        expect(response).to have_http_status(:unprocessable_content)
        expect(soon.reload.scheduled_at).to eq(Time.utc(2026, 11, 24, 9))
        bare = profile.posts.create!(user: creator)
        body = change(bare, status: "scheduled", scheduled_at: "2026-11-26T09:00:00.000Z")
        expect(response).to have_http_status(:unprocessable_content)
        expect(body["error"]).to be_present
      end
    end

    it "costs the same queries for two posts as for twelve" do
      2.times { |day| publish_post(profile, at: november + day.days) }
      calendar(from: november, to: december)
      few = queries_in { calendar(from: november, to: december) }

      10.times { |day| publish_post(profile, at: november + (day + 2).days) }
      many = queries_in { calendar(from: november, to: december) }

      expect(response.parsed_body["posts"].size).to eq(12)
      expect(many).to eq(few)
    end

    it "asks for days it can show: both ends, in order, six weeks at most" do
      [ [ nil, december ], [ november, nil ], [ december, november ], [ november, november + 46.days ] ].each do |from, to|
        calendar(from: from, to: to)
        expect(response).to have_http_status(:unprocessable_content)
      end

      get "/api/v1/posts/calendar", params: { from: "last week", to: december.iso8601 }, headers: auth_headers(creator)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "is the creator's own: a sign-in, posts switched on, and nobody else's posts" do
      theirs = publish_post(make_poster(create(:user), handle: "lena"), at: november + 1.day)

      get "/api/v1/posts/calendar", params: { from: november.iso8601, to: december.iso8601 }
      expect(response).to have_http_status(:unauthorized)

      body = calendar(from: november, to: december, as: theirs.user)
      expect(body["posts"].pluck("code")).to eq([ theirs.code ])
      expect(calendar(from: november, to: december)["posts"]).to eq([])

      profile.disable_feature!(:posts)
      calendar(from: november, to: december)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "suggestions" do
    let(:photo) { ready_photo(creator) }

    # The copilot with a stand-in for Claude; nothing leaves the machine.
    def fake_copilot(payload)
      client = Class.new do
        define_method(:initialize) { |data| @data = data }
        def messages = self

        def create(**)
          block = Struct.new(:type, :text).new(:text, @data.to_json)
          usage = Struct.new(:input_tokens, :output_tokens).new(900, 120)
          Struct.new(:stop_reason, :content, :model, :usage).new(:end_turn, [ block ], "claude-opus-5-5", usage)
        end
      end.new(payload)
      storage = instance_double(MediaStorage::Local)
      allow(storage).to receive(:download) { |_key, to:| File.binwrite(to, "webp-bytes") }
      PostCopilot.new(user: creator, client: client, storage: storage)
    end

    before { allow(PostCopilot).to receive(:configured?).and_return(true) }

    it "suggests alt text without using up the AI allowance" do
      allow(PostCopilot).to receive(:new).and_return(fake_copilot(photos: [ { number: 1, alt_text: "A bowl of ramen on a wooden table" } ]))

      post "/api/v1/posts/describe", params: { photo_ids: [ photo.id ] }, headers: auth_headers(creator), as: :json

      expect(response.parsed_body["alt_texts"]).to eq(photo.id.to_s => "A bowl of ramen on a wooden table")
      expect(PlanEntitlements.used(creator, :ai_runs)).to eq(0)
      expect(creator.copilot_runs.last.kind).to eq("alt_text")
    end

    it "returns only known creative hints with the same free description, for ready owned photos" do
      held = ready_photo(creator, status: "held")
      theirs = ready_photo(create(:user))
      another = ready_photo(creator)
      copilot = fake_copilot(photos: [
        { number: 2, alt_text: "A cup", subject: "unknown-category" },
        { number: 1, alt_text: "A game screen", subject: "gameplay" }
      ])
      allow(PostCopilot).to receive(:new).and_return(copilot)
      expect(copilot).to receive(:images).with([ photo, another ]).once.and_call_original

      post "/api/v1/posts/describe", params: { photo_ids: [ held.id, theirs.id, photo.id, another.id ] },
           headers: auth_headers(creator), as: :json

      expect(response.parsed_body["subjects"]).to eq(photo.id.to_s => "gameplay")
      expect(response.parsed_body["alt_texts"]).to eq(photo.id.to_s => "A game screen", another.id.to_s => "A cup")
      expect(creator.copilot_runs.pluck(:kind)).to eq([ "alt_text" ])
      expect(PlanEntitlements.used(creator, :ai_runs)).to eq(0)
    end

    it "writes a caption with tags, as one AI run" do
      allow(PostCopilot).to receive(:new).and_return(fake_copilot(caption: "Fresh noodles tonight.", tags: [ "#Ramen", "noodles!", "1st" ]))

      post "/api/v1/posts/caption", params: { photo_ids: [ photo.id ], notes: "dinner" }, headers: auth_headers(creator), as: :json

      body = response.parsed_body
      expect(body).to include("caption" => "Fresh noodles tonight.", "tags" => %w[ramen noodles])
      expect(PlanEntitlements.used(creator, :ai_runs)).to eq(1)
    end

    it "says plainly when the allowance is used up or suggestions are off" do
      PlanEntitlements.limit(creator, :ai_runs).times { creator.copilot_runs.create!(kind: "caption") }

      post "/api/v1/posts/caption", params: { photo_ids: [ photo.id ] }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body["upgrade"]).to be(true)

      allow(PostCopilot).to receive(:configured?).and_return(false)
      post "/api/v1/posts/describe", params: { photo_ids: [ photo.id ] }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body).to eq("alt_texts" => {}, "available" => false)
    end

    it "only describes the creator's own photos" do
      copilot = fake_copilot(photos: [])
      allow(PostCopilot).to receive(:new).and_return(copilot)
      theirs = ready_photo(create(:user))
      expect(copilot).to receive(:describe).with([ photo ]).and_return({})

      post "/api/v1/posts/describe", params: { photo_ids: [ theirs.id, photo.id ] }, headers: auth_headers(creator), as: :json
    end
  end

  describe "highlights" do
    it "makes a highlight from the creator's own posts only" do
      mine = publish_post(profile)
      theirs = publish_post(make_poster(create(:user), handle: "lena"))

      post "/api/v1/collections", params: { title: "Since 2019", post_ids: [ mine.id, theirs.id ] }, headers: auth_headers(creator), as: :json

      expect(response).to have_http_status(:created)
      expect(response.parsed_body.dig("collection", "post_ids")).to eq([ mine.id ])
      expect(response.parsed_body.dig("collection", "cover", "src")).to be_present
    end

    it "won't use another creator's photo as a cover" do
      collection = profile.collections.create!(title: "Work")
      theirs = publish_post(make_poster(create(:user), handle: "lena")).photos.first

      patch "/api/v1/collections/#{collection.id}", params: { cover_photo_id: theirs.id }, headers: auth_headers(creator), as: :json

      expect(collection.reload.cover_media_asset_id).to be_nil
    end
  end

  describe "the focal point" do
    it "re-cuts the grid tile under a new name", if: PhotoFixtures.imagemagick? do
      dir = Pathname(Dir.mktmpdir("recrop-spec"))
      MediaStorage.backend = MediaStorage::Local.new(dir)
      source = PhotoFixtures.make(dir.join("photo.jpg"), "-size", "1600x1000", "gradient:red-blue")
      asset = creator.media_assets.create!(content_type: "image/jpeg", byte_size: File.size(source), status: "uploaded")
      MediaStorage.backend.write(asset.upload_key, File.binread(source))
      MediaPipeline.new(asset).call
      old_key = asset.reload.variants.dig("grid", "key")

      patch "/api/v1/media/#{asset.id}", params: { focal_x: 0.9, focal_y: 0.5, alt_text: "A gradient" }, headers: auth_headers(creator), as: :json

      expect(response).to have_http_status(:ok)
      asset.reload
      expect(asset).to have_attributes(focal_x: 0.9, alt_text: "A gradient")
      expect(asset.variants.dig("grid", "key")).not_to eq(old_key)
      expect(MediaStorage.backend.head(asset.variants.dig("grid", "key"))).to be_present
      expect(MediaStorage.backend.head(old_key)).to be_nil
    ensure
      MediaStorage.backend = nil
      FileUtils.rm_rf(dir) if dir
    end
  end
end
