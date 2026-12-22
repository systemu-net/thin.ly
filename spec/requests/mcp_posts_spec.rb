require "rails_helper"
require "support/photo_links"

# The MCP tools for posts on the creator's own page: get_calendar, list_posts,
# create_post (from links to photos), reschedule_post and unschedule_post. The
# photo links are served by PhotoLinks, so nothing leaves the machine.
RSpec.describe "MCP: posts on the creator's page", type: :request do
  let(:profile) { make_poster(handle: "maria") }
  let(:user) { profile.user }
  let(:key) { ApiKey.generate!(user: user, name: "agent") }
  let(:dir) { Pathname(Dir.mktmpdir("mcp-posts-spec")) }
  let(:photo_url) { "https://photos.example/cup.jpg" }
  let(:second_url) { "https://photos.example/saucer.jpg" }
  let(:routes) do
    { photo_url => { body: photo_bytes }, second_url => { body: photo_bytes(:png) },
      "https://photos.example/page" => { body: photo_bytes(:html), type: "text/html" } }
  end

  before do
    stub_link_jobs
    MediaStorage.backend = MediaStorage::Local.new(dir.join("store"))
    photo_links(dns: { "photos.example" => [ PhotoLinks::PUBLIC_IP ], "intranet.example" => [ "10.0.0.7" ] }, routes: routes)
  end

  after do
    MediaStorage.backend = nil
    FileUtils.rm_rf(dir)
  end

  def rpc(method, params = nil, with: key)
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: method, params: params }.compact.to_json,
                 headers: { "Authorization" => "Bearer #{with.plaintext}", "CONTENT_TYPE" => "application/json" }
    json
  end

  def call_tool(name, arguments = nil, with: key, **more) = rpc("tools/call", { name: name, arguments: arguments || more }, with: with)["result"]
  def text(result) = result["content"].first["text"]

  # The photo pipeline, at once and without ImageMagick: what it would write.
  def instant_pipeline(status: "ready", error: nil)
    allow_any_instance_of(MediaPipeline).to receive(:call) do |pipeline|
      asset = pipeline.send(:asset)
      variants = %w[w320 w640 w1080 grid master].index_with do |name|
        { "key" => "media/public/#{asset.token}/#{name}.webp", "width" => 640, "height" => 800, "bytes" => 1_000 }
      end
      asset.update!(status: status, error: error, width: 2_000, height: 2_500, variants: status == "failed" ? {} : variants,
                    placeholder: "data:image/webp;base64,AAAA", dominant_color: "#a0b0c0", processed_at: Time.current)
      asset
    end
  end

  # Photos that take their time: queued, not made, until a spec makes them.
  def slow_photos
    stub_const("PostFromLinks::READY_WAIT", 0)
    queued = []
    allow(MediaProcessJob).to receive(:perform_later) { |id| queued << id }
    queued
  end

  def scheduled_post(at:)
    post = profile.posts.create!(user: user, caption: "Soon")
    ready_photo(user, post: post)
    post.update_columns(photos_count: 1)
    post.photos.reset
    post.schedule!(at)
  end

  def draft_post(photo: true)
    post = profile.posts.create!(user: user, caption: "Someday")
    if photo
      ready_photo(user, post: post)
      post.update_columns(photos_count: 1)
    end
    post
  end

  # Another worker's database session, holding a lock while the block runs.
  def holding_lock_elsewhere(key)
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    session = PG.connect({ dbname: config[:database], user: config[:username], password: config[:password],
                           host: config[:host], port: config[:port] }.compact)
    session.exec_params("SELECT pg_advisory_lock(hashtext($1))", [ key ])
    yield
  ensure
    session&.close
  end

  it "lists the post tools, and shows a read-only key only the tools that read" do
    tools = rpc("tools/list")["result"]["tools"]

    expect(tools.map { |tool| tool["name"] }).to include("get_calendar", "list_posts", "create_post", "reschedule_post", "unschedule_post")
    create = tools.find { |tool| tool["name"] == "create_post" }
    expect(create["inputSchema"]["required"]).to eq(%w[caption])
    expect(create["description"]).to include("text-only post")
    expect(create["annotations"]).to include("readOnlyHint" => false, "openWorldHint" => true)
    expect(tools.find { |tool| tool["name"] == "get_calendar" }["annotations"]).to include("readOnlyHint" => true)
    expect(rpc("initialize")["result"]["instructions"]).to include("create_post", "text-only post")

    read_key = ApiKey.generate!(user: user, name: "viewer", access: "read")
    names = rpc("tools/list", with: read_key)["result"]["tools"].map { |tool| tool["name"] }
    expect(names).to match_array(McpServer::TOOLS.reject { |tool| tool[:writes] }.map { |tool| tool[:name] })
    expect(names).to include("get_calendar", "list_posts", "get_campaign_report")
    expect(names).not_to include("create_post", "reschedule_post", "unschedule_post", "shorten_url")
  end

  it "drafts and schedules text without fetching photos" do
    draft = call_tool("create_post", caption: "Just words")
    expect(draft["structuredContent"]).to include("status" => "draft", "photos" => [])
    later = call_tool("create_post", caption: "Later", photo_urls: [], scheduled_at: 1.day.from_now.utc.iso8601)
    expect(later["structuredContent"]).to include("status" => "scheduled", "photos" => [])
    expect(fetched_links).to be_empty
  end

  it "creates and schedules a post from a photo link with a full key, end to end, and the minute job publishes it" do
    skip "ImageMagick is not installed" unless PhotoFixtures.imagemagick?

    routes[photo_url] = { body: File.binread(PhotoFixtures.make(dir.join("cup.jpg"), "-seed", "11", "-size", "800x1000", "plasma:fractal")) }
    at = 2.days.from_now.change(min: 0)
    local = at.in_time_zone("America/New_York")

    result = call_tool("create_post", photo_urls: [ photo_url ], caption: "Morning light #coffee", alt_texts: [ "A cup on a sill" ],
                                      scheduled_at: local.iso8601)

    expect(result["isError"]).to be(false)
    data = result["structuredContent"]
    post = Post.find(data["id"])
    expect(data).to include("status" => "scheduled", "outcome" => "scheduled", "scheduled_at" => at.utc.iso8601,
                            "caption" => "Morning light #coffee", "short_url" => post.short_url, "url" => post.page_url)
    expect(data["photos"].sole).to include("state" => "ready", "alt_text" => "A cup on a sill")
    expect(text(result)).to include("Scheduled to go out on @maria's page #{local.strftime('%a %-d %b %Y, %H:%M')} (UTC#{local.strftime('%:z')})",
                                    "Its link works from now on: #{post.short_url}")
    expect(post).to have_attributes(profile: profile, user: user, scheduled_at: at)
    expect(post.photos.sole).to have_attributes(status: "ready", alt_text: "A cup on a sill")
    expect(post.tags.pluck(:name)).to eq([ "coffee" ])
    expect(fetched_links.sole).to include(url: photo_url, ipaddr: PhotoLinks::PUBLIC_IP, proxy: nil)

    calendar = call_tool("get_calendar", from: (at - 1.day).to_date.iso8601, to: (at + 1.day).to_date.iso8601)["structuredContent"]
    expect(calendar["days"].sole).to include("date" => at.to_date.iso8601)
    expect(calendar["days"].sole["posts"].sole).to include("id" => post.id, "status" => "scheduled", "at" => at.utc.iso8601)
    expect(call_tool("list_posts")["structuredContent"]["posts"].map { |row| row["id"] }).to eq([ post.id ])

    travel_to(at + 1.minute) { PublishDuePostsJob.new.perform }
    expect(post.reload).to be_published
  end

  it "saves a draft when no time is given, with the photos in order" do
    instant_pipeline

    result = call_tool("create_post", photo_urls: [ photo_url, second_url ], caption: "Two cups", alt_texts: [ "A white cup" ])

    data = result["structuredContent"]
    expect(data).to include("status" => "draft", "outcome" => "draft")
    expect(data).not_to have_key("scheduled_at")
    expect(data["photos"].map { |photo| photo["state"] }).to eq(%w[ready ready])
    expect(data["photos"].first).to include("alt_text" => "A white cup")
    expect(data["edit_url"]).to end_with("/posts/#{data['id']}/edit")
    expect(text(result)).to start_with("Saved as a draft.\n")
    expect(Post.find(data["id"]).photos.map(&:content_type)).to eq(%w[image/jpeg image/png])
  end

  it "saves a draft that schedules itself once photos that took their time are ready" do
    queued = slow_photos
    at = 3.hours.from_now.change(sec: 0)

    result = call_tool("create_post", photo_urls: [ photo_url, second_url ], caption: "Slow light", scheduled_at: at.utc.iso8601)

    data = result["structuredContent"]
    expect(data).to include("status" => "draft", "outcome" => "waiting", "schedules_itself_at" => at.utc.iso8601)
    expect(data["photos"].map { |photo| photo["state"] }).to eq(%w[preparing preparing])
    expect(text(result)).to include("Saved as a draft for now: its photos are still being prepared. It schedules itself for")
    post = Post.find(data["id"])

    instant_pipeline
    MediaProcessJob.perform_now(queued.first)
    expect(post.reload).to have_attributes(status: "draft", schedule_when_ready_at: at)

    MediaProcessJob.perform_now(queued.last)
    expect(post.reload).to have_attributes(status: "scheduled", scheduled_at: at, schedule_when_ready_at: nil)
    expect(call_tool("list_posts")["structuredContent"]["posts"].map { |row| row["id"] }).to eq([ post.id ])
  end

  # The photo is ready either way; trouble scheduling the post used to be
  # swallowed, and nothing tried again, so the post stayed in drafts.
  it "keeps a waiting draft's request when scheduling fails, and the job's retry schedules it" do
    queued = slow_photos
    at = 3.hours.from_now.change(sec: 0)
    post = Post.find(call_tool("create_post", photo_urls: [ photo_url ], caption: "Flaky", scheduled_at: at.utc.iso8601)["structuredContent"]["id"])

    instant_pipeline
    attempts = 0
    allow(PostComposer).to receive(:new).and_wrap_original do |original, *args, **kwargs|
      attempts += 1
      raise ActiveRecord::ConnectionTimeoutError, "database busy" if attempts == 1

      original.call(*args, **kwargs)
    end

    expect { MediaProcessJob.perform_now(queued.sole) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
    expect(post.reload).to have_attributes(status: "draft", schedule_when_ready_at: at)
    expect(post.photos.sole).to be_ready

    MediaProcessJob.perform_now(queued.sole) # Sidekiq's retry: the photo is done, the scheduling isn't
    expect(post.reload).to have_attributes(status: "scheduled", scheduled_at: at, schedule_when_ready_at: nil)
  end

  # A deploy stops Sidekiq: a job still running when its time is up is stopped
  # with Sidekiq::Shutdown, which an ordinary rescue doesn't see, and queued
  # again.
  it "keeps a waiting draft's request when a deploy stops the job part way, and the job queued again schedules it" do
    queued = slow_photos
    at = 3.hours.from_now.change(sec: 0)
    post = Post.find(call_tool("create_post", photo_urls: [ photo_url ], caption: "Deploy", scheduled_at: at.utc.iso8601)["structuredContent"]["id"])

    instant_pipeline
    attempts = 0
    allow(PostComposer).to receive(:new).and_wrap_original do |original, *args, **kwargs|
      attempts += 1
      raise Sidekiq::Shutdown if attempts == 1

      original.call(*args, **kwargs)
    end

    expect { MediaProcessJob.perform_now(queued.sole) }.to raise_error(Sidekiq::Shutdown)
    expect(post.reload).to have_attributes(status: "draft", schedule_when_ready_at: at)

    MediaProcessJob.perform_now(queued.sole)
    expect(post.reload).to have_attributes(status: "scheduled", scheduled_at: at, schedule_when_ready_at: nil)
  end

  # Two photos finishing together both look. The try holding the post's lock
  # schedules it; the other leaves it to that one, and the request stays.
  it "leaves a waiting draft to the try already scheduling it" do
    queued = slow_photos
    at = 3.hours.from_now.change(sec: 0)
    post = Post.find(call_tool("create_post", photo_urls: [ photo_url ], caption: "Together", scheduled_at: at.utc.iso8601)["structuredContent"]["id"])
    instant_pipeline

    holding_lock_elsewhere(PendingSchedule.lock_key(post)) do
      MediaProcessJob.perform_now(queued.sole)
      expect(post.reload).to have_attributes(status: "draft", schedule_when_ready_at: at)
    end

    expect(PendingSchedule.attempt(post)).to eq(:scheduled)
    expect(post.reload).to have_attributes(status: "scheduled", scheduled_at: at, schedule_when_ready_at: nil)
  end

  it "moves or cancels a draft that's waiting for its photos" do
    queued = slow_photos
    data = call_tool("create_post", photo_urls: [ photo_url ], caption: "Slow", scheduled_at: 2.hours.from_now.utc.iso8601)["structuredContent"]
    post = Post.find(data["id"])
    later = 6.hours.from_now.change(sec: 0)

    moved = call_tool("reschedule_post", post_id: post.id, scheduled_at: later.utc.iso8601)
    expect(text(moved)).to start_with("Its photos are still being prepared, so it stays a draft for now and schedules itself for")
    expect(post.reload.schedule_when_ready_at).to eq(later)

    cancelled = call_tool("unschedule_post", post_id: post.id)
    expect(text(cancelled)).to start_with("It won't schedule itself any more, and stays in drafts.")

    instant_pipeline
    MediaProcessJob.perform_now(queued.sole)
    expect(post.reload).to have_attributes(status: "draft", schedule_when_ready_at: nil)
    expect(post.photos.sole).to be_ready
  end

  it "keeps a draft with a held photo until the review, then schedules it, or says why not" do
    instant_pipeline(status: "held")
    at = 1.day.from_now.change(sec: 0)
    admin = create(:user, role: "admin")

    held = call_tool("create_post", photo_urls: [ photo_url ], caption: "Held", scheduled_at: at.utc.iso8601)
    expect(held["structuredContent"]).to include("status" => "draft", "outcome" => "held")
    expect(held["structuredContent"]["photos"].sole).to include("state" => "waiting for a review")
    expect(text(held)).to include("a photo is waiting for a review before it can be posted")
    allowed = Post.find(held["structuredContent"]["id"])

    patch "/api/v1/admin/held_photos/#{allowed.photos.sole.id}", params: { decision: "allow" }, headers: auth_headers(admin), as: :json
    expect(response).to have_http_status(:ok)
    expect(allowed.reload).to have_attributes(status: "scheduled", scheduled_at: at, schedule_when_ready_at: nil)

    removed = Post.find(call_tool("create_post", photo_urls: [ second_url ], caption: "Held too", scheduled_at: at.utc.iso8601)["structuredContent"]["id"])
    patch "/api/v1/admin/held_photos/#{removed.photos.sole.id}", params: { decision: "remove" }, headers: auth_headers(admin), as: :json
    expect(removed.reload).to have_attributes(status: "draft", schedule_when_ready_at: nil)
    notice = Notification.find_by!(recipient: user, kind: "post.not_published", subject: removed)
    expect(notice.data["reason"]).to eq("A photo couldn't be used. Remove it and try another.")
  end

  it "leaves a waiting draft in drafts, and tells the creator, when its time comes before its photos" do
    queued = slow_photos
    at = 2.minutes.from_now
    post = Post.find(call_tool("create_post", photo_urls: [ photo_url ], caption: "Late", scheduled_at: at.utc.iso8601)["structuredContent"]["id"])

    instant_pipeline
    travel_to(at + 1.minute) { MediaProcessJob.perform_now(queued.sole) }

    expect(post.reload).to have_attributes(status: "draft", schedule_when_ready_at: nil)
    expect(Notification.find_by!(kind: "post.not_published", subject: post).data["reason"]).to eq("Its photos weren't ready in time.")
  end

  it "refuses what it can't use in plain words, and leaves nothing behind" do
    instant_pipeline

    { { photo_urls: [ "http://photos.example/cup.jpg" ] } => "Use an https:// link to the photo.",
      { photo_urls: [ "https://intranet.example/cup.jpg" ] } => "That link points to a private network. Use a public link to the photo.",
      { photo_urls: [ photo_url, "https://photos.example/page" ] } => "Photo 2: That link isn't a JPEG, PNG, WebP or HEIC photo.",
      { photo_urls: [ photo_url ] * 11 } => "A post can have up to 10 photos.",
      { photo_urls: [ photo_url ], caption: "x" * 2_201 } => "A caption can be up to 2,200 characters.",
      { photo_urls: [ photo_url ], scheduled_at: "2026-12-03T09:00" } =>
        "Give scheduled_at as ISO 8601 with its time zone, e.g. 2026-12-03T09:00:00-05:00 or 2026-12-03T14:00:00Z.",
      { caption: "  " } => "Missing required argument: caption" }.each do |arguments, reason|
      result = call_tool("create_post", { caption: "Coffee" }.merge(arguments))
      expect(result).to include("isError" => true)
      expect(text(result)).to eq(reason)
    end
    past = call_tool("create_post", photo_urls: [ photo_url ], caption: "Coffee", scheduled_at: 1.hour.ago.utc.iso8601)
    expect(text(past)).to start_with("scheduled_at has to be in the future.")
    expect(text(call_tool("create_post", photo_urls: [ photo_url ]))).to eq("Missing required argument: caption")

    instant_pipeline(status: "failed", error: "This file isn't a photo we can read. Try a JPEG, PNG, WebP or HEIC.")
    failed = call_tool("create_post", photo_urls: [ photo_url ], caption: "Coffee")
    expect(text(failed)).to eq("Photo 1 couldn't be used: This file isn't a photo we can read. Try a JPEG, PNG, WebP or HEIC.")

    expect(Post.count).to eq(0)
    expect(MediaAsset.count).to eq(0)
  end

  it "passes the Free plan's limit on scheduled posts through as it is, and still saves drafts" do
    instant_pipeline
    expect(PlanEntitlements.limit(user, :scheduled_posts)).to eq(10)
    10.times { |day| profile.posts.create!(user: user, caption: "Day #{day}").update_columns(status: "scheduled", scheduled_at: (day + 1).days.from_now) }

    capped = call_tool("create_post", photo_urls: [ photo_url ], caption: "One more", scheduled_at: 1.day.from_now.utc.iso8601)

    expect(capped).to include("isError" => true)
    expect(text(capped)).to eq(PlanEntitlements.scheduling_limit_message(user))
    expect(text(capped)).to include("upgrade")
    expect(Post.count).to eq(10)
    expect(MediaAsset.count).to eq(0)
    expect(call_tool("create_post", photo_urls: [ photo_url ], caption: "One more")["structuredContent"]).to include("status" => "draft")
  end

  it "reschedules and unschedules posts that haven't gone out, and leaves the rest alone" do
    scheduled = scheduled_post(at: 1.day.from_now)
    draft = draft_post
    empty = profile.posts.create!(user: user)
    published = publish_post(profile)
    later = 4.days.from_now.change(sec: 0)

    moved = call_tool("reschedule_post", post_id: scheduled.id, scheduled_at: later.utc.iso8601)
    expect(text(moved)).to start_with("Moved to #{later.utc.strftime('%a %-d %b %Y, %H:%M')} (UTC).")
    expect(scheduled.reload.scheduled_at).to eq(later)

    expect(text(call_tool("reschedule_post", post_id: draft.id, scheduled_at: later.utc.iso8601))).to start_with("Scheduled for")
    expect(draft.reload).to be_scheduled

    { published.id => "This post is already out, so it can't be moved.", empty.id => "Write a post or add a photo." }.each do |id, reason|
      result = call_tool("reschedule_post", post_id: id, scheduled_at: later.utc.iso8601)
      expect(result).to include("isError" => true)
      expect(text(result)).to eq(reason)
    end
    expect(text(call_tool("reschedule_post", post_id: scheduled.id, scheduled_at: 1.minute.ago.utc.iso8601))).to start_with("scheduled_at has to be in the future")

    expect(text(call_tool("unschedule_post", post_id: scheduled.id))).to start_with("Moved back to drafts.")
    expect(scheduled.reload).to have_attributes(status: "draft", scheduled_at: nil)
    expect(text(call_tool("unschedule_post", post_id: scheduled.id))).to start_with("It's a draft already")
    gone = call_tool("unschedule_post", post_id: published.id)
    expect(gone).to include("isError" => true)
    expect(text(gone)).to include("already out")
    expect(published.reload).to be_published
  end

  it "lists posts by status and shows the calendar by day, in a time zone" do
    travel_to(Time.utc(2026, 11, 25, 12)) do
      late = publish_post(profile, caption: "Late night", at: Time.utc(2026, 11, 24, 3, 30)) # 22:30 on the 23rd in New York
      noon = publish_post(profile, caption: "Noon", at: Time.utc(2026, 11, 24, 17))
      soon = scheduled_post(at: Time.utc(2026, 11, 26, 14))
      draft = draft_post

      result = call_tool("get_calendar", from: "2026-11-23", to: "2026-11-26", time_zone: "America/New_York")
      calendar = result["structuredContent"]
      expect(calendar).to include("time_zone" => "America/New_York", "posted" => 2, "scheduled" => 1, "drafts_not_on_calendar" => 1, "more" => false)
      expect(calendar["days"].map { |day| [ day["date"], day["posts"].map { |row| row["id"] } ] })
        .to eq([ [ "2026-11-23", [ late.id ] ], [ "2026-11-24", [ noon.id ] ], [ "2026-11-26", [ soon.id ] ] ])
      expect(calendar["days"].last["posts"].sole).to include("at" => "2026-11-26T09:00:00-05:00", "status" => "scheduled")
      expect(text(result)).to start_with("2 posted and 1 scheduled between Mon 23 Nov and Thu 26 Nov 2026 (America/New_York). " \
                                         "1 draft isn't on the calendar")

      default = call_tool("get_calendar")["structuredContent"]
      expect(default).to include("time_zone" => "UTC", "from" => "2026-11-25T00:00:00Z", "to" => "2026-12-25T00:00:00Z")

      published = call_tool("list_posts", status: "published")["structuredContent"]
      expect(published["posts"].map { |row| row["id"] }).to eq([ noon.id, late.id ])
      expect(published["counts"]).to include("published" => 2, "scheduled" => 1, "draft" => 1, "archived" => 0)
      expect(call_tool("list_posts", status: "draft")["structuredContent"]["posts"].sole).to include("id" => draft.id, "status" => "draft")
      expect(text(call_tool("list_posts"))).to start_with("1 of 1 scheduled post, soonest first.")

      { { from: "2026-11-01", to: "2026-12-31" } => "The calendar shows up to 45 days at a time.",
        { from: "2026-11-26", to: "2026-11-23" } => "from must be before to.",
        { from: "next week" } => "from must be a date (YYYY-MM-DD) or an ISO 8601 time.",
        { time_zone: "Mars/Olympus" } => "Unknown time zone \"Mars/Olympus\". Use an IANA name such as America/New_York." }.each do |arguments, reason|
        expect(text(call_tool("get_calendar", arguments))).to eq(reason)
      end
      expect(text(call_tool("list_posts", status: "deleted"))).to eq("status must be one of draft, scheduled, published, archived.")
    end
  end

  it "keeps to the key owner's own page, and keeps a read-only key to reading" do
    theirs = scheduled_post(at: 1.day.from_now).tap { |post| post.update_columns(profile_id: make_poster(create(:user), handle: "lena").id) }

    expect(text(call_tool("unschedule_post", post_id: theirs.id))).to eq("No post #{theirs.id} on this page. Use list_posts or get_calendar to see the ids.")
    expect(theirs.reload).to be_scheduled

    read_key = ApiKey.generate!(user: user, name: "viewer", access: "read")
    refused = call_tool("create_post", { photo_urls: [ photo_url ], caption: "Coffee" }, with: read_key)
    expect(text(refused)).to include("read-only")
    expect(call_tool("list_posts", {}, with: read_key)).to include("isError" => false)
    expect(fetched_links).to be_empty

    stranger = ApiKey.generate!(user: create(:user), name: "someone")
    expect(text(call_tool("list_posts", {}, with: stranger))).to eq("Posts aren't switched on for this account's page yet.")
    expect(Post.count).to eq(1)
  end

  it "limits how many posts one key makes in an hour" do
    with_fake_redis do
      stub_const("PostThrottle::PER_HOUR", 1)
      instant_pipeline

      expect(call_tool("create_post", photo_urls: [ photo_url ], caption: "One")).to include("isError" => false)
      again = call_tool("create_post", photo_urls: [ photo_url ], caption: "Two")

      expect(again).to include("isError" => true)
      expect(text(again)).to eq("That's a lot of posts in an hour. Give it a little while.")
      expect(fetched_links.size).to eq(1)
      expect(Post.count).to eq(1)
    end
  end
end
