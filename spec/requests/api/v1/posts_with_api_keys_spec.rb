require "rails_helper"
require "support/photo_links"

# Posts and photos driven by API keys instead of a browser (REST): what a
# full-access key and a read-only key may do, a photo brought in from a link,
# the Idempotency-Key header on creating, and the per-key limit on posts.
RSpec.describe "Posts and photos with an API key", type: :request do
  let(:profile) { make_poster }
  let(:creator) { profile.user }
  let(:full_key) { ApiKey.generate!(user: creator, name: "scheduler") }
  let(:read_key) { ApiKey.generate!(user: creator, name: "dashboard", access: "read") }
  let(:dir) { Pathname(Dir.mktmpdir("posts-api-spec")) }

  before do
    stub_link_jobs
    MediaStorage.backend = MediaStorage::Local.new(dir.join("store"))
  end

  after do
    MediaStorage.backend = nil
    FileUtils.rm_rf(dir)
  end

  def bearer(key, **more) = { "Authorization" => "Bearer #{key.plaintext}" }.merge(more)

  def schedule_body(photo, at: 2.days.from_now, caption: "Morning light")
    { caption: caption, photo_ids: [ photo.id ], status: "scheduled", scheduled_at: at.utc.iso8601 }
  end

  describe "full access and read-only keys" do
    it "lets a full-access key list, schedule, move, unschedule and delete posts" do
      get "/api/v1/posts", headers: bearer(full_key)
      expect(response).to have_http_status(:ok)

      post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:created)
      id = json.dig("post", "id")
      expect(json.dig("post", "status")).to eq("scheduled")

      later = 5.days.from_now.change(usec: 0)
      patch "/api/v1/posts/#{id}", params: { status: "scheduled", scheduled_at: later.iso8601 }, headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:ok)
      expect(Time.iso8601(json.dig("post", "scheduled_at"))).to eq(later)

      get "/api/v1/posts/calendar", params: { from: 4.days.from_now.iso8601, to: 6.days.from_now.iso8601 }, headers: bearer(full_key)
      expect(json["posts"].map { |row| row["id"] }).to eq([ id ])

      patch "/api/v1/posts/#{id}", params: { status: "draft" }, headers: bearer(full_key), as: :json
      expect(json.dig("post", "status")).to eq("draft")

      delete "/api/v1/posts/#{id}", headers: bearer(full_key)
      expect(response).to have_http_status(:no_content)
    end

    it "lets a read-only key read posts and the calendar, and change nothing" do
      scheduled = profile.posts.create!(user: creator, caption: "Soon")
      ready_photo(creator, post: scheduled)
      scheduled.update_columns(photos_count: 1)
      scheduled.photos.reset
      scheduled.schedule!(1.day.from_now)

      get "/api/v1/posts", params: { status: "scheduled" }, headers: bearer(read_key)
      expect(json["posts"].map { |row| row["id"] }).to eq([ scheduled.id ])
      get "/api/v1/posts/#{scheduled.id}", headers: bearer(read_key)
      expect(response).to have_http_status(:ok)
      get "/api/v1/posts/calendar", params: { from: Time.current.iso8601, to: 3.days.from_now.iso8601 }, headers: bearer(read_key)
      expect(response).to have_http_status(:ok)

      [ -> { post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: bearer(read_key), as: :json },
        -> { patch "/api/v1/posts/#{scheduled.id}", params: { status: "draft" }, headers: bearer(read_key), as: :json },
        -> { delete "/api/v1/posts/#{scheduled.id}", headers: bearer(read_key) } ].each do |request|
        request.call
        expect(response).to have_http_status(:forbidden)
        expect(json["error"]).to eq("This API key is read-only.")
      end
      expect(scheduled.reload).to be_scheduled
      expect(Post.count).to eq(1)
    end

    it "lets a full-access key handle photos, and a read-only key only look at them" do
      photo_links(dns: { "photos.example" => [ PhotoLinks::PUBLIC_IP ] }, routes: { "https://photos.example/cup.jpg" => { body: photo_bytes } })
      allow(MediaProcessJob).to receive(:perform_later)

      post "/api/v1/media", params: { content_type: "image/jpeg", byte_size: 1_000 }, headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:created)
      expect(json["upload"]).to include("method" => "PUT")

      post "/api/v1/media", params: { url: "https://photos.example/cup.jpg" }, headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:accepted)
      id = json.dig("media", "id")

      get "/api/v1/media/#{id}", headers: bearer(read_key)
      expect(response).to have_http_status(:ok)
      expect(json.dig("media", "status")).to eq("uploaded")

      [ -> { post "/api/v1/media", params: { url: "https://photos.example/cup.jpg" }, headers: bearer(read_key), as: :json },
        -> { post "/api/v1/media/#{id}/complete", headers: bearer(read_key) },
        -> { patch "/api/v1/media/#{id}", params: { alt_text: "x" }, headers: bearer(read_key), as: :json },
        -> { delete "/api/v1/media/#{id}", headers: bearer(read_key) } ].each do |request|
        request.call
        expect(response).to have_http_status(:forbidden)
      end

      delete "/api/v1/media/#{id}", headers: bearer(full_key)
      expect(response).to have_http_status(:no_content)
    end

    it "reaches only the key owner's own posts and photos" do
      theirs = publish_post(make_poster(create(:user), handle: "lena"))

      get "/api/v1/posts/#{theirs.id}", headers: bearer(full_key)
      expect(response).to have_http_status(:not_found)
      patch "/api/v1/posts/#{theirs.id}", params: { caption: "mine now" }, headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:not_found)
      get "/api/v1/media/#{theirs.photos.first.id}", headers: bearer(full_key)
      expect(response).to have_http_status(:not_found)
      expect(theirs.reload.caption).to eq("A photo")
    end
  end

  describe "a photo from a link" do
    it "is fetched, made ready and posted, end to end" do
      skip "ImageMagick is not installed" unless PhotoFixtures.imagemagick?

      jpeg = PhotoFixtures.make(dir.join("cup.jpg"), "-seed", "7", "-size", "800x1000", "plasma:fractal")
      photo_links(dns: { "photos.example" => [ PhotoLinks::PUBLIC_IP ] }, routes: { "https://photos.example/cup.jpg" => { body: File.binread(jpeg) } })

      post "/api/v1/media", params: { url: "https://photos.example/cup.jpg", alt_text: "A cup on a sill" },
                            headers: bearer(full_key, "Idempotency-Key" => "photo-1"), as: :json
      expect(response).to have_http_status(:accepted)
      id = json.dig("media", "id")

      get "/api/v1/media/#{id}", headers: bearer(full_key)
      expect(json["media"]).to include("status" => "ready", "alt_text" => "A cup on a sill")

      post "/api/v1/posts", params: schedule_body(MediaAsset.find(id), caption: "Morning light #coffee"),
                            headers: bearer(full_key, "Idempotency-Key" => "post-1"), as: :json
      expect(response).to have_http_status(:created)
      expect(json["post"]).to include("status" => "scheduled")
      expect(json.dig("post", "photos").sole).to include("id" => id, "alt_text" => "A cup on a sill")
    end

    it "is refused with a reason when it isn't a public https photo, and leaves nothing behind" do
      photo_links(
        dns: { "photos.example" => [ PhotoLinks::PUBLIC_IP ], "intranet.example" => [ "10.0.0.8" ] },
        routes: { "https://photos.example/hop" => { status: 302, headers: { "Location" => "https://intranet.example/cup.jpg" } },
                  "https://photos.example/page" => { body: photo_bytes(:html), type: "text/html" } }
      )

      { "http://photos.example/cup.jpg" => "Use an https:// link to the photo.",
        "https://intranet.example/cup.jpg" => "That link points to a private network. Use a public link to the photo.",
        "https://169.254.169.254/latest/meta-data" => "That link points to a private network. Use a public link to the photo.",
        "https://photos.example/hop" => "That link points to a private network. Use a public link to the photo.",
        "https://photos.example/page" => "That link isn't a JPEG, PNG, WebP or HEIC photo." }.each do |url, reason|
        post "/api/v1/media", params: { url: url }, headers: bearer(full_key), as: :json
        expect(response).to have_http_status(:unprocessable_content)
        expect(json["error"]).to eq(reason)
      end
      expect(MediaAsset.count).to eq(0)
      expect(fetched_links.map { |fetch| fetch[:url] }).to eq(%w[https://photos.example/hop https://photos.example/page])
    end
  end

  describe "Idempotency-Key" do
    it "answers a retry with the first answer instead of making a second post" do
      body = schedule_body(ready_photo(creator))
      headers = bearer(full_key, "Idempotency-Key" => "launch-post-1")

      post "/api/v1/posts", params: body, headers: headers, as: :json
      first = response.body
      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotent-Replayed"]).to be_nil

      post "/api/v1/posts", params: body.to_a.reverse.to_h, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotent-Replayed"]).to eq("true")
      expect(response.body).to eq(first)
      expect(Post.count).to eq(1)
    end

    it "refuses the same key for a different request, and keeps keys apart per person" do
      headers = bearer(full_key, "Idempotency-Key" => "same-key")
      post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: headers, as: :json
      expect(response).to have_http_status(:created)

      post "/api/v1/posts", params: schedule_body(ready_photo(creator), caption: "Something else"), headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to include("already used for a different request")

      other = make_poster(create(:user), handle: "lena")
      other_key = ApiKey.generate!(user: other.user, name: "theirs")
      post "/api/v1/posts", params: schedule_body(ready_photo(other.user)), headers: bearer(other_key, "Idempotency-Key" => "same-key"), as: :json
      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotent-Replayed"]).to be_nil
      expect(Post.count).to eq(2)
    end

    it "keeps nothing for a request that failed, so it can be retried with the same key" do
      waiting = ready_photo(creator, status: "processing")
      headers = bearer(full_key, "Idempotency-Key" => "retry-me")

      post "/api/v1/posts", params: schedule_body(waiting), headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to include("still being prepared")

      waiting.update!(status: "ready")
      post "/api/v1/posts", params: schedule_body(waiting), headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotent-Replayed"]).to be_nil
      expect(Post.count).to eq(1)
    end

    it "says a request is still being handled, and frees a key whose request was cut off" do
      body = schedule_body(ready_photo(creator))
      headers = bearer(full_key, "Idempotency-Key" => "slow-one")
      allow_any_instance_of(IdempotencyKey).to receive(:remember!) # the first request never finishes keeping its answer
      allow_any_instance_of(IdempotencyKey).to receive(:delete)

      post "/api/v1/posts", params: body, headers: headers, as: :json
      expect(response).to have_http_status(:created)

      post "/api/v1/posts", params: body, headers: headers, as: :json
      expect(response).to have_http_status(:conflict)
      expect(json["error"]).to include("still being handled")

      travel_to(3.minutes.from_now) do
        post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: headers, as: :json
        expect(response).to have_http_status(:created)
      end
    end

    it "remembers a key for a day" do
      headers = bearer(full_key, "Idempotency-Key" => "daily")
      post "/api/v1/posts", params: { caption: "Draft one", photo_ids: [ ready_photo(creator).id ] }, headers: headers, as: :json

      travel_to(25.hours.from_now) do
        post "/api/v1/posts", params: { caption: "Draft one", photo_ids: [ ready_photo(creator).id ] }, headers: headers, as: :json
        expect(response.headers["Idempotent-Replayed"]).to be_nil
      end
      expect(Post.count).to eq(2)
      expect(IdempotencyKey.count).to eq(1)
    end

    it "works the same for photos, from an upload or a link" do
      photo_links(dns: { "photos.example" => [ PhotoLinks::PUBLIC_IP ] }, routes: { "https://photos.example/cup.jpg" => { body: photo_bytes } })
      allow(MediaProcessJob).to receive(:perform_later)

      2.times { post "/api/v1/media", params: { content_type: "image/png", byte_size: 500 }, headers: bearer(full_key, "Idempotency-Key" => "upload-1"), as: :json }
      expect(response.headers["Idempotent-Replayed"]).to eq("true")

      2.times { post "/api/v1/media", params: { url: "https://photos.example/cup.jpg" }, headers: bearer(full_key, "Idempotency-Key" => "link-1"), as: :json }
      expect(response).to have_http_status(:accepted)
      expect(response.headers["Idempotent-Replayed"]).to eq("true")

      expect(MediaAsset.count).to eq(2)
      expect(fetched_links.size).to eq(1)
    end

    it "takes keys of up to 255 characters, and changes nothing without one" do
      post "/api/v1/posts", params: { caption: "x", photo_ids: [ ready_photo(creator).id ] }, headers: bearer(full_key, "Idempotency-Key" => "k" * 256), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to eq("Idempotency-Key can be up to 255 characters.")

      photo = ready_photo(creator)
      post "/api/v1/posts", params: { caption: "x", photo_ids: [ photo.id ] }, headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:created)
      expect(IdempotencyKey.count).to eq(0)
    end
  end

  describe "the limit on posts per key" do
    around { |example| with_fake_redis { example.run } }

    before { stub_const("PostThrottle::PER_HOUR", 2) }

    it "stops a key after its posts for the hour, without holding up its other keys, the browser or a retry" do
      first_body = schedule_body(ready_photo(creator))
      first_headers = bearer(full_key, "Idempotency-Key" => "first")
      post "/api/v1/posts", params: first_body, headers: first_headers, as: :json
      post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:created)

      post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: bearer(full_key), as: :json
      expect(response).to have_http_status(:too_many_requests)
      expect(json["error"]).to eq("That's a lot of posts in an hour. Give it a little while.")
      expect(response.headers["Retry-After"].to_i).to be_between(1, 3_600)

      post "/api/v1/posts", params: first_body, headers: first_headers, as: :json
      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotent-Replayed"]).to eq("true")

      second_key = ApiKey.generate!(user: creator, name: "another agent")
      post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: bearer(second_key), as: :json
      expect(response).to have_http_status(:created)

      post "/api/v1/posts", params: schedule_body(ready_photo(creator)), headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)
      expect(Post.count).to eq(4)
    end
  end
end
