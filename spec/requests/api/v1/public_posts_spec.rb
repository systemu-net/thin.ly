require "rails_helper"

# Posts as visitors see them (CREATOR_PAGES.md §1, phase 2).
RSpec.describe "Posts (public)", type: :request do
  include AuthHelpers

  let(:profile) { make_poster }
  let(:creator) { profile.user }

  describe "what is visible" do
    it "reports upload availability to the owner even when photos are off" do
      allow(MediaStorage).to receive(:configured?).and_return(false)
      get "/api/v1/current_user", headers: auth_headers(creator)
      expect(response.parsed_body["user"]).to include("posts_enabled" => true, "photo_uploads_enabled" => false)
      get "/api/v1/profiles/maria", headers: auth_headers(creator)
      expect(response.parsed_body).to include("photo_uploads_enabled" => false)
      get "/api/v1/profiles/maria"
      expect(response.parsed_body).not_to have_key("photo_uploads_enabled")
    end

    it "previews text in the grid without revealing members-only words" do
      profile.enable_feature!(:members)
      words = "A long story. " * 25
      story = publish_post(profile, photos: 0, caption: words)
      exclusive = publish_post(profile, photos: 0, caption: "Members secret", audience: "members")

      get "/api/v1/profiles/maria/posts"
      tiles = response.parsed_body["posts"].index_by { |tile| tile["code"] }
      expect(tiles[story.code]).to include("cover" => nil, "text_preview" => words.squish.truncate(180))
      expect(tiles[exclusive.code]).to include("locked" => true, "text_preview" => nil)
      expect(response.body).not_to include("Members secret")

      get "/api/v1/profiles/maria/posts/#{story.code}"
      expect(response.parsed_body["post"]).to include("caption" => words, "photos" => [])
      get "/api/v1/profiles/maria/posts/#{exclusive.code}"
      expect(response.parsed_body["post"]).to include("caption" => nil, "locked" => true)
      get "/api/v1/profiles/maria/posts", headers: auth_headers(creator)
      expect(response.parsed_body["posts"].find { |tile| tile["code"] == exclusive.code }["text_preview"]).to eq("Members secret")
    end

    it "shows only published posts of public pages with posts switched on" do
      published = publish_post(profile, caption: "Out")
      profile.posts.create!(user: creator, caption: "Draft")
      archived = publish_post(profile, caption: "Gone")
      archived.archive!

      get "/api/v1/profiles/maria/posts"
      expect(response.parsed_body["posts"].pluck("code")).to eq([ published.code ])

      get "/api/v1/profiles/maria/posts/#{archived.code}"
      expect(response).to have_http_status(:not_found)

      profile.disable_feature!(:posts)
      get "/api/v1/profiles/maria/posts"
      expect(response).to have_http_status(:not_found)

      profile.enable_feature!(:posts)
      profile.update!(privacy: profile.privacy.merge("is_public" => false))
      get "/api/v1/profiles/maria/posts/#{published.code}"
      expect(response).to have_http_status(:not_found)
    end

    it "lets the owner of a private page see and open their posts on it, and nobody else" do
      post_record = publish_post(profile, caption: "Out")
      collection = profile.collections.create!(title: "Since 2019")
      collection.assign_posts!([ post_record.id ])
      profile.update!(privacy: profile.privacy.merge("is_public" => false))
      owner = auth_headers(creator)

      get "/api/v1/profiles/maria", headers: owner
      expect(response.parsed_body).to include("posts_enabled" => true, "posts_count" => 1, "is_public" => false)

      get "/api/v1/profiles/maria/posts", headers: owner
      expect(response.parsed_body["posts"].pluck("code")).to eq([ post_record.code ])
      get "/api/v1/profiles/maria/posts/#{post_record.code}", headers: owner
      expect(response).to have_http_status(:ok)
      get "/api/v1/profiles/maria/highlights/#{collection.id}", headers: owner
      expect(response).to have_http_status(:ok)

      post "/api/v1/profiles/maria/posts/#{post_record.code}/view", headers: owner
      expect(PostDailyStat.where(post: post_record).sum(:views)).to eq(0)

      [ {}, auth_headers(create(:user)) ].each do |headers|
        get "/api/v1/profiles/maria/posts", headers: headers
        expect(response).to have_http_status(:not_found)
        get "/api/v1/profiles/maria/posts/#{post_record.code}", headers: headers
        expect(response).to have_http_status(:not_found)
      end
    end

    it "comes with the profile, so the page paints in one request" do
      pinned = publish_post(profile, caption: "Pinned", at: 3.days.ago)
      pinned.pin!
      latest = publish_post(profile, caption: "Latest")
      collection = profile.collections.create!(title: "Since 2019")
      collection.assign_posts!([ pinned.id ])

      get "/api/v1/profiles/maria"

      body = response.parsed_body
      expect(body).to include("posts_enabled" => true, "posts_count" => 2)
      expect(body.dig("grid", "pinned").pluck("code")).to eq([ pinned.code ])
      expect(body.dig("grid", "posts").pluck("code")).to eq([ latest.code ])
      expect(body["highlights"]).to eq([ { "id" => collection.id, "title" => "Since 2019", "count" => 1,
                                           "cover" => body["highlights"].first["cover"] } ])
      expect(body.dig("highlights", 0, "cover", "src")).to include("/grid.webp")

      profile.disable_feature!(:posts)
      get "/api/v1/profiles/maria"
      expect(response.parsed_body).to include("posts_enabled" => false)
      expect(response.parsed_body).not_to have_key("grid")
    end
  end

  describe "the grid" do
    it "pages newest first by cursor, with pins only on the first page" do
      posts = Array.new(5) { |index| publish_post(profile, caption: "Post #{index}", at: (10 - index).hours.ago) }
      posts[1].pin!
      stub_const("PublicPosts::PAGE_SIZE", 2)

      get "/api/v1/profiles/maria/posts"
      first = response.parsed_body
      expect(first["pinned"].pluck("code")).to eq([ posts[1].code ])
      expect(first["posts"].pluck("code")).to eq([ posts[4].code, posts[3].code ])

      get "/api/v1/profiles/maria/posts", params: { cursor: first["next_cursor"] }
      second = response.parsed_body
      expect(second["pinned"]).to eq([])
      expect(second["posts"].pluck("code")).to eq([ posts[2].code, posts[0].code ])
      expect(second["next_cursor"]).to be_nil

      get "/api/v1/profiles/maria/posts", params: { cursor: "not-a-cursor" }
      expect(response.parsed_body["posts"].size).to eq(2)
    end

    it "describes each tile: the 4:5 cut, its placeholder and alt text" do
      post_record = publish_post(profile, photos: 3)
      post_record.photos.first.update!(alt_text: "Three mugs on a shelf")

      get "/api/v1/profiles/maria/posts"

      tile = response.parsed_body["posts"].first
      expect(tile).to include("code" => post_record.code, "photos_count" => 3, "pinned" => false)
      expect(tile["cover"]).to include("width" => 640, "height" => 800, "alt" => "Three mugs on a shelf",
                                       "placeholder" => "data:image/webp;base64,AAAA", "color" => "#a0b0c0")
    end

    it "is answered from the index on published posts" do
      publish_post(profile)
      sql = PublicPosts.scope(profile).where(pinned_at: nil).newest_first
                       .where("(posts.published_at, posts.id) < (?, ?)", Time.current, 1_000_000).limit(25).to_sql

      plan = ActiveRecord::Base.transaction do
        ActiveRecord::Base.connection.execute("SET LOCAL enable_seqscan = off")
        ActiveRecord::Base.connection.select_values("EXPLAIN #{sql}").join("\n")
      end

      expect(plan).to include("index_posts_published_grid")
    end
  end

  describe "the viewer" do
    it "gives every photo, the caption, the links and the posts either side" do
      older = publish_post(profile, caption: "Older", at: 2.days.ago)
      post_record = publish_post(profile, caption: "Middle #ceramics", photos: 2, at: 1.day.ago)
      newer = publish_post(profile, caption: "Newer")

      get "/api/v1/profiles/maria/posts/#{post_record.code}"

      body = response.parsed_body["post"]
      expect(body).to include("caption" => "Middle #ceramics", "tags" => [ "ceramics" ], "aspect" => "4:5",
                              "newer_code" => newer.code, "older_code" => older.code)
      expect(body["photos"].size).to eq(2)
      expect(body["photos"].first).to include("width" => 2000, "height" => 2500, "focal_x" => 0.5, "alt" => "Photo 1 of 2 by @maria")
      expect(body["photos"].first["srcset"]).to include("320w", "1080w")
      expect(body["url"]).to eq("#{profile.public_url}/p/#{post_record.code}")
      expect(body.dig("author", "handle")).to eq("maria")
    end

    it "shows how many supported after a post only when the creator chooses to" do
      enable_support_payments
      page = make_creator_ready(creator)
      post_record = publish_post(profile, ask_for_support: true)
      create_paid_support(page, post: post_record)

      get "/api/v1/profiles/maria/posts/#{post_record.code}"
      expect(response.parsed_body.dig("post", "support")).to eq("ask" => true, "supporters_count" => nil)

      post_record.update!(show_support_count: true)
      get "/api/v1/profiles/maria/posts/#{post_record.code}"
      expect(response.parsed_body.dig("post", "support", "supporters_count")).to eq(1)
    end

    it "serves the post's QR code" do
      post_record = publish_post(profile)

      get "/api/v1/profiles/maria/posts/#{post_record.code}/qr"

      expect(response.media_type).to eq("image/svg+xml")
      expect(response.body).to include("<svg")
    end

    it "serves the QR code as soon as the link works: scheduled, and archived too, but not a draft" do
      scheduled = profile.posts.create!(user: creator, caption: "Soon")
      ready_photo(creator, post: scheduled, position: 0)
      scheduled.update_columns(photos_count: 1)
      scheduled.photos.reset
      scheduled.schedule!(1.day.from_now)
      archived = publish_post(profile)
      archived.archive!
      draft = profile.posts.create!(user: creator, code: "Draft01")

      [ scheduled, archived ].each do |shown|
        get "/api/v1/profiles/maria/posts/#{shown.code}/qr"
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("image/svg+xml")
      end

      # The post itself stays out of sight until it's out.
      get "/api/v1/profiles/maria/posts/#{scheduled.code}"
      expect(response).to have_http_status(:not_found)

      get "/api/v1/profiles/maria/posts/#{draft.code}/qr"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "counting views" do
    it "adds to one row per day, counts unique viewers, and skips the creator and crawlers" do
      post_record = publish_post(profile)

      with_fake_redis do
        2.times { post "/api/v1/profiles/maria/posts/#{post_record.code}/view", headers: { "User-Agent" => "Mozilla/5.0 Phone" } }
        post "/api/v1/profiles/maria/posts/#{post_record.code}/view", headers: { "User-Agent" => "Mozilla/5.0 Laptop" }
        post "/api/v1/profiles/maria/posts/#{post_record.code}/view", headers: auth_headers(creator)
        post "/api/v1/profiles/maria/posts/#{post_record.code}/view", headers: { "User-Agent" => "Googlebot/2.1" }
      end

      expect(response).to have_http_status(:no_content)
      expect(PostDailyStat.where(post: post_record).pluck(:date, :views, :unique_viewers)).to eq([ [ Date.current, 3, 2 ] ])
    end
  end

  describe "highlights" do
    it "opens with the published posts in the creator's order" do
      first = publish_post(profile)
      second = publish_post(profile, caption: "A note", photos: 0)
      draft = profile.posts.create!(user: creator)
      collection = profile.collections.create!(title: "Work")
      collection.assign_posts!([ second.id, draft.id, first.id ])
      expect(collection.cover).to eq(first.photos.first)

      get "/api/v1/profiles/maria/highlights/#{collection.id}"

      expect(response.parsed_body.dig("highlight", "posts").pluck("code")).to eq([ second.code, first.code ])

      get "/api/v1/profiles/maria/highlights/#{profile.collections.create!(title: 'Empty').id}"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "Support this post" do
    before do
      enable_support_payments
      make_creator_ready(creator)
      stub_checkout_session_create
    end

    it "remembers which post a supporter paid from" do
      post_record = publish_post(profile)

      post "/api/v1/profiles/maria/support", params: { quantity: 1, post_code: post_record.code }, as: :json

      expect(response).to have_http_status(:created)
      expect(Support.last.post).to eq(post_record)
    end

    it "ignores a post that isn't this creator's, or isn't out" do
      other = publish_post(make_poster(create(:user), handle: "lena"))
      draft = profile.posts.create!(user: creator)

      [ other.code, "zzz", nil ].each do |code|
        post "/api/v1/profiles/maria/support", params: { quantity: 1, post_code: code }, as: :json
        expect(Support.last.post).to be_nil
      end
      expect(draft.code).to be_nil
    end

    it "comes with a post opened away from the creator's page (a #tag's): the card, not the wall" do
      post_record = publish_post(profile, ask_for_support: true)
      create_paid_support(profile.reload.support_page, post: post_record)

      get "/api/v1/profiles/maria/posts/#{post_record.code}?with=support"

      support = response.parsed_body.dig("post", "author", "support")
      expect(support).to include("unit_emoji" => "☕", "unit_price_cents" => 500, "supporters_count" => 1)
      expect(support).to eq(SupportPayments::PublicBlock.for(Profile.find(profile.id)).except(:recent, :recent_total).as_json)

      # On the creator's own page it comes once, with the page.
      get "/api/v1/profiles/maria/posts/#{post_record.code}"
      expect(response.parsed_body.dig("post", "author")).not_to have_key("support")
    end

    it "says there's none when the creator isn't taking support" do
      profile.reload.support_page.update!(enabled: false)
      post_record = publish_post(profile)

      get "/api/v1/profiles/maria/posts/#{post_record.code}?with=support"

      expect(response.parsed_body.dig("post", "author")).to include("support" => nil)
    end
  end

  describe "link previews" do
    it "shows the post's first photo, large, with the caption" do
      post_record = publish_post(profile, caption: "New glaze test #ceramics")
      post_record.photos.first.update!(alt_text: "A green bowl")

      get "/@maria/p/#{post_record.code}", headers: { "User-Agent" => "WhatsApp/2.23" }

      html = response.body
      expect(html).to include(%(<meta property="og:title" content="#{profile.display_name} on thin.ly: “New glaze test #ceramics”"))
      expect(html).to match(%r{<meta property="og:image" content="https?://[^"]+/api/v1/profiles/maria/posts/#{post_record.code}/share\.jpg\?v=#{post_record.photos.first.id}"})
      expect(html).to include(%(<meta property="og:image:width" content="1080"))
      expect(html).to include(%(<meta property="og:image:alt" content="A green bowl"))
      expect(html).to include(%(<meta name="twitter:card" content="summary_large_image"))
      expect(html).to include(%("@type":"SocialMediaPosting"))
    end

    it "answers crawlers that ask for anything (Accept: */*), as WhatsApp and Facebook do" do
      post_record = publish_post(profile)

      get "/@maria/p/#{post_record.code}", headers: { "Accept" => "*/*", "User-Agent" => "facebookexternalhit/1.1" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(<meta name="twitter:card" content="summary_large_image"))

      get "/@maria", headers: { "Accept" => "*/*" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<title>#{profile.display_name} (@maria) · thin.ly</title>")
    end

    it "previews a post opened from a #tag's page as the post, at its own address" do
      post_record = publish_post(profile, caption: "New glaze test #ceramics")

      get "/tags/ceramics/@maria/p/#{post_record.code}", headers: { "Accept" => "*/*", "User-Agent" => "facebookexternalhit/1.1" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(<meta property="og:title" content="#{profile.display_name} on thin.ly: “New glaze test #ceramics”"))
      expect(response.body).to match(%r{<meta property="og:url" content="https?://[^"]+/@maria/p/#{post_record.code}"})

      get "/tags/ceramics", headers: { "Accept" => "*/*" }
      expect(response).to have_http_status(:ok)
    end

    it "serves the preview photo as a JPEG", if: PhotoFixtures.imagemagick? do
      dir = Pathname(Dir.mktmpdir("share-image-spec"))
      MediaStorage.backend = MediaStorage::Local.new(dir)
      post_record = publish_post(profile)
      webp = dir.join("w1080.webp")
      ImageProcessing::MiniMagick.source(PhotoFixtures.make(dir.join("p.jpg"), "-size", "400x500", "gradient:red-blue").to_s)
                                 .convert("webp").call(destination: webp.to_s)
      MediaStorage.backend.write(post_record.photos.first.variants.dig("w1080", "key"), File.binread(webp))

      get "/api/v1/profiles/maria/posts/#{post_record.code}/share.jpg"

      expect(response.media_type).to eq("image/jpeg")
      expect(response.body.b).to start_with("\xFF\xD8\xFF".b)
      expect(response.headers["Cache-Control"]).to include("public")
    ensure
      MediaStorage.backend = nil
      FileUtils.rm_rf(dir) if dir
    end

    it "asks search engines to skip a post that isn't there" do
      publish_post(profile)

      get "/@maria/p/nope123"

      expect(response.body).to include(%(<meta name="robots" content="noindex, nofollow"))
      expect(response.body).to include("This post isn&#39;t here anymore.")
    end
  end
end
