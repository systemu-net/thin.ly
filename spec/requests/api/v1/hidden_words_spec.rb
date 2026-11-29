require "rails_helper"

# Hidden words (CREATOR_PAGES.md §11, phase 4): the owner's list, comments
# held for their review (still seen by their writer, by nobody else), the
# one notice that never quotes them, and Show and Remove.
RSpec.describe "Hidden words", type: :request do
  include AuthHelpers

  let!(:profile) { make_poster.tap { |page| page.update!(display_name: "Maria", hidden_words: [ "spam", "free followers" ]) } }
  let(:creator) { profile.user }
  let(:fan) { named("Anna") }
  let(:ben) { named("Ben") }
  let!(:photo_post) { publish_post(profile, caption: "Night walk") }
  let(:path) { "/api/v1/profiles/maria/posts/#{photo_post.code}/comments" }

  def named(name)
    create(:user, onboarding: "fan").tap { |user| user.profile.update!(display_name: name) }
  end

  def say(user, body, reply_to: nil)
    post path, params: { body: body, reply_to_id: reply_to&.id }.compact, headers: auth_headers(user), as: :json
    response.parsed_body["comment"]
  end

  describe "the list" do
    it "is the owner's alone, tidied as it's saved" do
      patch "/api/v1/profile", params: { profile: { hidden_words: [ " Idiot ", "idiot", "free  followers", "" ] } }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["hidden_words"]).to eq([ "Idiot", "free followers" ])

      get "/api/v1/profiles/maria", headers: auth_headers(creator)
      expect(response.parsed_body).to include("hidden_words" => [ "Idiot", "free followers" ], "held_comments_count" => 0)

      [ {}, auth_headers(fan) ].each do |headers|
        get "/api/v1/profiles/maria", headers: headers
        expect(response.parsed_body).not_to have_key("hidden_words")
        expect(response.parsed_body).not_to have_key("held_comments_count")
      end

      patch "/api/v1/profile", params: { profile: { hidden_words: [] } }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body["hidden_words"]).to eq([])
    end

    it "has limits, said plainly" do
      patch "/api/v1/profile", params: { profile: { hidden_words: (1..201).map { |n| "word#{n}" } } }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"]).to eq([ "You can hide up to 200 words and phrases." ])

      patch "/api/v1/profile", params: { profile: { hidden_words: [ "x" * 61 ] } }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body["errors"].first).to end_with("each word or phrase can be up to 60 characters.")
      expect(profile.reload.hidden_words).to eq([ "spam", "free followers" ])
    end
  end

  describe "a comment with a hidden word" do
    it "still shows to its writer, as if it went through, and to nobody else" do
      mine = say(fan, "Get FREE followers at my page")
      expect(response).to have_http_status(:created)
      expect(mine).to include("body" => "Get FREE followers at my page", "mine" => true, "replyable" => false)
      expect(mine).not_to have_key("held_for")
      expect(response.parsed_body["comments_count"]).to eq(1)
      expect(Comment.last).to have_attributes(status: "held", held_for: [ "free followers" ])
      expect(photo_post.reload.comments_count).to eq(0)

      get path, headers: auth_headers(fan)
      expect(response.parsed_body["comments"].pluck("id")).to eq([ mine["id"] ])
      expect(response.parsed_body["count"]).to eq(1)
      get "/api/v1/profiles/maria/posts/#{photo_post.code}", headers: auth_headers(fan)
      expect(response.parsed_body.dig("post", "comments_count")).to eq(1)

      [ {}, auth_headers(ben) ].each do |headers|
        get path, headers: headers
        expect(response.parsed_body).to include("comments" => [], "count" => 0)
      end
      get "/api/v1/profiles/maria/posts/#{photo_post.code}"
      expect(response.parsed_body.dig("post", "comments_count")).to eq(0)

      get path, headers: auth_headers(creator)
      expect(response.parsed_body).to include("comments" => [], "held_count" => 1)
    end

    it "tells the creator in one notice that never quotes it, and tells nobody else" do
      [ fan, ben ]
      ActionMailer::Base.deliveries.clear
      say(fan, "spam spam spam")
      top = Comment.create!(post: photo_post, user: creator, body: "Thanks all")
      say(ben, "more spam", reply_to: top)

      expect(creator.notifications.pluck(:kind)).to eq([ "comment.held" ])
      expect(ActionMailer::Base.deliveries).to be_empty
      get "/api/v1/notifications", headers: auth_headers(creator)
      notice = response.parsed_body["notifications"].first
      expect(notice).to include("text" => "2 comments are waiting for your review", "href" => "/@maria?held=1")
      expect(notice["text"]).not_to include("spam")
    end

    it "holds common offensive words on every page unless the owner switches that off" do
      held = say(fan, "just kys")
      expect(Comment.find(held["id"])).to have_attributes(status: "held", held_for: [], held_offensive: true)

      get "/api/v1/profile/held_comments", headers: auth_headers(creator)
      expect(response.parsed_body["comments"].first).to include("held_for" => [], "held_offensive" => true)
      get "/api/v1/profiles/maria", headers: auth_headers(creator)
      expect(response.parsed_body["hide_offensive_comments"]).to be(true)

      patch "/api/v1/profile", params: { profile: { hide_offensive_comments: false } }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body["hide_offensive_comments"]).to be(false)
      say(ben, "kys")
      expect(Comment.last).to have_attributes(status: "visible", held_offensive: false)

      # Showing one clears why it was held.
      post "/api/v1/comments/#{held['id']}/approve", headers: auth_headers(creator)
      expect(Comment.find(held["id"])).to have_attributes(status: "visible", held_offensive: false)
    end

    it "never holds the creator's own words" do
      say(creator, "No spam here, please")
      expect(Comment.last.status).to eq("visible")
      expect(photo_post.reload.comments_count).to eq(1)
    end

    it "can't be answered, not even by its writer" do
      held = Comment.find(say(fan, "spam")["id"])
      say(ben, "Agreed", reply_to: held)
      expect(response).to have_http_status(:not_found)
      say(fan, "Me again", reply_to: held)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "the review" do
    it "lists what's waiting with the words that held it, across posts or for one" do
      other = publish_post(profile, caption: "Second")
      say(fan, "spam")
      post "/api/v1/profiles/maria/posts/#{other.code}/comments", params: { body: "free followers here" }, headers: auth_headers(ben), as: :json

      get "/api/v1/profile/held_comments", headers: auth_headers(creator)
      body = response.parsed_body
      expect(body["count"]).to eq(2)
      expect(body["comments"].map { |c| [ c["body"], c["held_for"], c.dig("post", "code") ] })
        .to eq([ [ "free followers here", [ "free followers" ], other.code ], [ "spam", [ "spam" ], photo_post.code ] ])

      get "/api/v1/profile/held_comments", params: { post: photo_post.code }, headers: auth_headers(creator)
      expect(response.parsed_body).to include("count" => 1)

      get "/api/v1/profile/held_comments", headers: auth_headers(fan)
      expect(response.parsed_body).to include("comments" => [], "count" => 0)
      get "/api/v1/profile/held_comments"
      expect(response).to have_http_status(:unauthorized)
    end

    it "shows one to everyone, telling whoever it answers, and the notice goes once nothing waits" do
      top = Comment.find(say(fan, "Lovely")["id"])
      reply = Comment.find(say(ben, "@anna spam is everywhere", reply_to: top)["id"])
      expect(fan.notifications.count).to eq(0)

      post "/api/v1/comments/#{reply.id}/approve", headers: auth_headers(fan)
      expect(response).to have_http_status(:not_found)

      post "/api/v1/comments/#{reply.id}/approve", headers: auth_headers(creator)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("comments_count" => 2)
      expect(reply.reload).to have_attributes(status: "visible", held_for: [])
      expect(top.reload.replies_count).to eq(1)
      expect(fan.notifications.pluck(:kind)).to eq([ "comment.reply" ])
      expect(creator.notifications.where(kind: "comment.held")).to be_empty

      get "#{path}/#{top.id}/replies"
      expect(response.parsed_body["replies"].pluck("body")).to eq([ "@anna spam is everywhere" ])
    end

    it "removes one for good, and its writer can delete their own" do
      first = Comment.find(say(fan, "spam one")["id"])
      second = Comment.find(say(ben, "spam two")["id"])

      delete "/api/v1/comments/#{first.id}", headers: auth_headers(ben)
      expect(response).to have_http_status(:not_found)
      delete "/api/v1/comments/#{first.id}", headers: auth_headers(creator)
      expect(first.reload.status).to eq("removed")
      expect(creator.notifications.where(kind: "comment.held").count).to eq(1)

      delete "/api/v1/comments/#{second.id}", headers: auth_headers(ben)
      expect(Comment.exists?(second.id)).to be(false)
      expect(creator.notifications.where(kind: "comment.held")).to be_empty
      expect(photo_post.reload.comments_count).to eq(0)
    end

    it "lets the creator report a held comment or block its writer, and nobody else" do
      held = Comment.find(say(fan, "spam")["id"])

      post "/api/v1/reports", params: { comment_id: held.id, reason: "spam" }, headers: auth_headers(ben), as: :json
      expect(response).to have_http_status(:not_found)
      post "/api/v1/reports", params: { comment_id: held.id, reason: "spam" }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)

      post "/api/v1/blocks", params: { comment_id: held.id }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)
      expect(held.reload.status).to eq("removed")
      expect(creator.notifications.where(kind: "comment.held")).to be_empty
    end
  end
end
