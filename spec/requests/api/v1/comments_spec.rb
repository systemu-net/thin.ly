require "rails_helper"

# Comments and replies (CREATOR_PAGES.md §1, phase 4): who may read and write,
# one level of replies, what gets cleaned, deleting and removing (systemu.net
# bug #2), the notices, each viewer's blocks, and reporting.
RSpec.describe "Comments", type: :request do
  include AuthHelpers

  let!(:profile) { make_poster.tap { |page| page.update!(display_name: "Maria") } }
  let(:creator) { profile.user }
  let(:fan) { named("Anna") }
  let(:ben) { named("Ben") }
  let!(:photo_post) { publish_post(profile, caption: "Night walk") }
  let(:path) { "/api/v1/profiles/maria/posts/#{photo_post.code}/comments" }

  def named(name)
    create(:user, onboarding: "fan").tap { |user| user.profile.update!(display_name: name) }
  end

  # => the comment's JSON (nil when refused; see `response`).
  def say(user, body, reply_to: nil, to: path)
    post to, params: { body: body, reply_to_id: reply_to&.id }.compact, headers: auth_headers(user), as: :json
    response.parsed_body["comment"]
  end

  it "shows a comment straight away, newest first, to everyone" do
    first = say(fan, "Love this")
    expect(response).to have_http_status(:created)
    expect(first).to include("body" => "Love this", "parent_id" => nil, "replies_count" => 0, "mine" => true, "can_remove" => false)
    # A fan's page is private, so their name isn't a link.
    expect(first["author"]).to include("name" => "Anna", "creator" => false, "href" => nil)
    say(ben, "Same")
    expect(response.parsed_body["comments_count"]).to eq(2)

    get path
    expect(response.parsed_body["comments"].pluck("body")).to eq([ "Same", "Love this" ])
    expect(response.parsed_body).to include("count" => 2, "rule" => "sign_in", "next_cursor" => nil)
    expect(response.parsed_body["comments"].pluck("mine")).to eq([ false, false ])

    get path, headers: auth_headers(creator)
    expect(response.parsed_body["comments"].pluck("can_remove")).to eq([ true, true ])
    expect(response.parsed_body["rule"]).to eq("open")

    get "/api/v1/profiles/maria/posts/#{photo_post.code}"
    expect(response.parsed_body["post"]["comments_count"]).to eq(2)
  end

  it "pages through the comments" do
    stub_const("PostComments::PAGE", 2)
    3.times { |number| say(fan, "Comment #{number}") }

    get path
    expect(response.parsed_body["comments"].pluck("body")).to eq([ "Comment 2", "Comment 1" ])
    get path, params: { cursor: response.parsed_body["next_cursor"] }
    expect(response.parsed_body["comments"].pluck("body")).to eq([ "Comment 0" ])
    expect(response.parsed_body["next_cursor"]).to be_nil
  end

  describe "replies" do
    it "answers anyone's comment, one level deep, oldest first" do
      top = say(fan, "Where is this?")
      answer = say(creator, "@anna Lisbon", reply_to: Comment.find(top["id"]))
      expect(answer).to include("parent_id" => top["id"])
      expect(answer["author"]).to include("name" => "Maria", "creator" => true, "href" => "/@maria")
      # Answering a reply files it under the same top comment.
      again = say(ben, "@maria thanks", reply_to: Comment.find(answer["id"]))
      expect(again["parent_id"]).to eq(top["id"])

      get path
      expect(response.parsed_body["comments"].map { |c| [ c["body"], c["replies_count"] ] }).to eq([ [ "Where is this?", 2 ] ])
      expect(response.parsed_body["count"]).to eq(3)

      get "#{path}/#{top['id']}/replies"
      expect(response.parsed_body["replies"].pluck("body")).to eq([ "@anna Lisbon", "@maria thanks" ])

      # A link from a notice opens the whole thread, from a reply too.
      get "#{path}/#{again['id']}"
      expect(response.parsed_body["comment"]["id"]).to eq(top["id"])
      expect(response.parsed_body["replies"].size).to eq(2)
    end

    it "tells whoever was answered, and the creator, but nobody about their own words" do
      top = Comment.find(say(fan, "Where is this?")["id"])
      say(fan, "Me again", reply_to: top)
      creators_reply = Comment.find(say(creator, "Lisbon", reply_to: top)["id"])
      say(ben, "Thank you!", reply_to: creators_reply)
      say(ben, "Lovely", reply_to: top)

      expect(fan.notifications.pluck(:kind)).to eq(%w[comment.reply comment.reply])
      expect(creator.notifications.pluck(:kind).tally).to eq("comment.new" => 3, "comment.reply" => 1)
      expect(ben.notifications.count).to eq(0)

      get "/api/v1/notifications", headers: auth_headers(fan)
      latest = response.parsed_body["notifications"].first
      expect(latest).to include("text" => "Ben replied to your comment: “Lovely”", "kind" => "comment.reply")
      expect(latest["href"]).to eq("/@maria/p/#{photo_post.code}?comment=#{Comment.last.id}")
      expect(latest["actor"]).to include("name" => "Ben")
    end

    it "can't answer a comment on another post" do
      elsewhere = PostComments.create!(publish_post(profile, caption: "Other"), user: ben, body: "Elsewhere")
      say(fan, "Hm", reply_to: elsewhere)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "who may comment" do
    it "needs an account" do
      post path, params: { body: "Hi" }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "follows the post's setting: off for everyone, or supporters and members only" do
      photo_post.update!(comments_mode: "off")
      say(fan, "Hi")
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include("error" => "Comments are off for this post.", "rule" => "off")
      say(creator, "Hi")
      expect(response).to have_http_status(:unprocessable_content)
      get path
      expect(response.parsed_body["rule"]).to eq("off")

      photo_post.update!(comments_mode: "supporters")
      say(fan, "Hi")
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to eq("Only supporters and members can comment on this post.")
      say(creator, "Thanks, everyone")
      expect(response).to have_http_status(:created)
    end

    it "counts a supporter by account, by the email they gave as a guest, or as a member" do
      enable_support_payments
      page = make_creator_ready(creator)
      photo_post.update!(comments_mode: "supporters")

      create_paid_support(page, supporter_user: fan, supporter_name: "Anna")
      say(fan, "From a supporter")
      expect(response).to have_http_status(:created)

      # stripe_session_for gives the guest's email as Fan@Example.com. It counts
      # only once the account has shown that address is theirs: anyone can sign
      # up with an address, and a guest supporter's would otherwise open
      # supporters-only comments.
      guest = create(:user, onboarding: "fan", email: "fan@example.com")
      create_paid_support(page)
      say(guest, "Not shown the address is theirs yet")
      expect(response).to have_http_status(:forbidden)

      guest.verify_email!
      say(guest, "From a guest supporter")
      expect(response).to have_http_status(:created)

      member = named("Cleo")
      create_membership(profile, member: member)
      say(member, "From a member")
      expect(response).to have_http_status(:created)

      say(ben, "Not yet")
      expect(response).to have_http_status(:forbidden)
    end

    it "is closed across a block, and a locked post's comments stay with its members" do
      Block.create!(blocker: creator, blocked: fan)
      say(fan, "Hi")
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to eq("You can't do that on this post.")

      members = make_members_creator(create(:user), handle: "demo")
      tier = create_tier(members)
      locked = publish_post(members, caption: "For members", audience: "members", min_tier: tier)
      locked_path = "/api/v1/profiles/demo/posts/#{locked.code}/comments"

      get locked_path
      expect(response).to have_http_status(:forbidden)
      say(ben, "Hi", to: locked_path)
      expect(response).to have_http_status(:forbidden)

      create_membership(members, member: ben, tier: tier)
      say(ben, "Hi", to: locked_path)
      expect(response).to have_http_status(:created)
      get locked_path, headers: auth_headers(ben)
      expect(response.parsed_body["comments"].size).to eq(1)
    end

    it "cleans what's written, and refuses empty, long and repeated comments" do
      expect(say(fan, "  Hello​ there\r\n\r\n\r\n\r\nfriend ‮again  ")["body"]).to eq("Hello there\n\nfriend again")
      say(fan, " ​ ")
      expect(response.parsed_body["error"]).to eq("Write something first.")
      say(fan, "x" * 1001)
      expect(response.parsed_body["error"]).to eq("Comments can be up to 1,000 characters.")
      say(fan, "Hello there\n\nfriend again")
      expect(response.parsed_body["error"]).to eq("You've just posted that.")
      # Emoji made with the zero-width joiner survive.
      expect(say(fan, "👩‍🎨 yes")["body"]).to eq("👩‍🎨 yes")
    end

    it "never takes the writer from the request (systemu.net bug #1)" do
      post path, params: { body: "Hi", user_id: ben.id }, headers: auth_headers(fan), as: :json
      expect(Comment.last.user).to eq(fan)
    end

    it "takes nothing from API keys and slows down a flood" do
      key = ApiKey.generate!(user: fan, name: "bot")
      post path, params: { body: "Spam" }, headers: { "Authorization" => "Bearer #{key.plaintext}" }, as: :json
      expect(response).to have_http_status(:forbidden)

      allow(RequestThrottle).to receive(:allow?).and_call_original
      allow(RequestThrottle).to receive(:allow?).with("social:comment:#{fan.id}:m", limit: 8, period: 60).and_return(false)
      say(fan, "Again")
      expect(response).to have_http_status(:too_many_requests)
      expect(Comment.count).to eq(0)
    end
  end

  describe "taking a comment down" do
    it "lets its writer delete it, replies and all, and nobody else (systemu.net bug #2)" do
      top = Comment.find(say(fan, "Where?")["id"])
      reply = Comment.find(say(ben, "Lisbon", reply_to: top)["id"])

      delete "/api/v1/comments/#{top.id}", headers: auth_headers(ben)
      expect(response).to have_http_status(:not_found)
      delete "/api/v1/comments/#{reply.id}"
      expect(response).to have_http_status(:unauthorized)

      delete "/api/v1/comments/#{top.id}", headers: auth_headers(fan)
      expect(response.parsed_body).to eq("comments_count" => 0)
      expect(Comment.count).to eq(0)
      expect(Notification.where(subject_type: "Comment")).to be_empty
    end

    it "lets the creator remove anyone's on their own posts: hidden from all, kept for reports" do
      top = Comment.find(say(fan, "Rude")["id"])
      say(ben, "Agreed", reply_to: top)
      someone_else = make_poster(create(:user), handle: "demo").user

      delete "/api/v1/comments/#{top.id}", headers: auth_headers(someone_else)
      expect(response).to have_http_status(:not_found)

      delete "/api/v1/comments/#{top.id}", headers: auth_headers(creator)
      expect(response.parsed_body).to eq("comments_count" => 0)
      expect(top.reload).to have_attributes(status: "removed", removed_by_id: creator.id)
      expect(Comment.where(status: "removed").count).to eq(2)
      get path
      expect(response.parsed_body["comments"]).to be_empty
      expect(creator.notifications.where(subject_type: "Comment")).to be_empty
    end
  end

  it "spares each viewer the comments of people they blocked or who blocked them" do
    say(fan, "From Anna")
    say(ben, "From Ben")
    Block.create!(blocker: fan, blocked: ben)

    get path, headers: auth_headers(fan)
    expect(response.parsed_body["comments"].pluck("body")).to eq([ "From Anna" ])
    get path, headers: auth_headers(ben)
    expect(response.parsed_body["comments"].pluck("body")).to eq([ "From Ben" ])
    get path
    expect(response.parsed_body["comments"].size).to eq(2)

    say(ben, "Hey", reply_to: Comment.find_by(body: "From Anna"))
    expect(response).to have_http_status(:not_found)
  end

  describe "reporting and blocking from a comment" do
    it "reports a comment someone can see but didn't write; an admin acting on it removes it" do
      comment = Comment.find(say(fan, "Buy followers at spam.example")["id"])
      post "/api/v1/reports", params: { comment_id: comment.id, reason: "spam" }, headers: auth_headers(fan), as: :json
      expect(response.parsed_body["error"]).to eq("That's your own comment.")

      post "/api/v1/reports", params: { comment_id: comment.id, reason: "spam" }, as: :json
      expect(response).to have_http_status(:created)
      report = Report.last
      expect(report.subject).to eq(comment)

      admin = create(:user, role: "admin")
      get "/api/v1/admin/reports", headers: auth_headers(admin)
      subject = response.parsed_body["reports"].first["subject"]
      expect(subject).to include("type" => "Comment", "href" => "/@maria/p/#{photo_post.code}?comment=#{comment.id}", "public" => true)
      expect(subject["label"]).to start_with("Comment by @#{fan.profile.handle} on @maria's post: “Buy followers")

      patch "/api/v1/admin/reports/#{report.id}", params: { status: "actioned" }, headers: auth_headers(admin), as: :json
      expect(response).to have_http_status(:ok)
      expect(comment.reload.status).to eq("removed")
    end

    it "can't report a comment on a post they can't open" do
      members = make_members_creator(create(:user), handle: "demo")
      locked = publish_post(members, caption: "For members", audience: "members", min_tier: create_tier(members))
      hidden = PostComments.create!(locked, user: members.user, body: "Members only")

      post "/api/v1/reports", params: { comment_id: hidden.id, reason: "spam" }, headers: auth_headers(ben), as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "blocks whoever wrote it, which takes their comment down too" do
      comment = Comment.find(say(fan, "Rude")["id"])
      post "/api/v1/blocks", params: { comment_id: comment.id }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)
      expect(Block.last).to have_attributes(blocker_id: creator.id, blocked_id: fan.id)
      expect(comment.reload.status).to eq("removed")
      expect(photo_post.reload.comments_count).to eq(0)
    end
  end
end
