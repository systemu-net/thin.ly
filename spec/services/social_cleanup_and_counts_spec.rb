require "rails_helper"

# What a block undoes, the nightly recount, and a deleted account's trail
# (CREATOR_PAGES.md §8 and §11, phase 4).
RSpec.describe "Blocks, counts and leaving", type: :model do
  let(:maria) { make_poster(create(:user), handle: "maria") }
  let(:demo) { make_poster(create(:user), handle: "demo") }
  let(:fan) { create(:user, onboarding: "fan") }

  describe "a block" do
    it "removes follows, likes and comments both ways, and the notices between them, but not saves" do
      marias_post = publish_post(maria, caption: "Maria's")
      demos_post = publish_post(demo, caption: "Demo's")
      Engagement.follow!(demo.user, maria)
      Engagement.follow!(maria.user, demo)
      Engagement.like!(marias_post, demo.user)
      Engagement.like!(demos_post, maria.user)
      Engagement.like!(marias_post, fan)
      Engagement.save!(marias_post, demo.user)
      PostComments.create!(marias_post, user: demo.user, body: "From demo")
      PostComments.create!(demos_post, user: maria.user, body: "From maria")
      PostComments.create!(marias_post, user: fan, body: "From a fan")

      Block.create!(blocker: maria.user, blocked: demo.user)

      expect(Follow.count).to eq(0)
      expect(PostLike.pluck(:user_id)).to eq([ fan.id ])
      expect(Comment.visible.pluck(:body)).to eq([ "From a fan" ])
      expect(PostSave.count).to eq(1)
      expect(marias_post.reload).to have_attributes(likes_count: 1, comments_count: 1, saves_count: 1)
      expect(demos_post.reload).to have_attributes(likes_count: 0, comments_count: 0)
      expect(maria.reload).to have_attributes(followers_count: 0, following_count: 0)
      expect(Notification.where(recipient: maria.user, actor: demo.user)).to be_empty
      expect(Notification.where(recipient: maria.user, actor: fan).pluck(:kind)).to contain_exactly("post.liked", "comment.new")
    end
  end

  describe "the nightly recount" do
    it "puts drifted counters right and leaves the rest alone" do
      post_record = publish_post(maria, caption: "One")
      Engagement.like!(post_record, fan)
      Engagement.follow!(fan, maria)
      top = PostComments.create!(post_record, user: fan, body: "Top")
      PostComments.create!(post_record, user: maria.user, body: "Reply", reply_to: top)
      post_record.update_columns(likes_count: 9, comments_count: 0)
      top.update_columns(replies_count: 5)
      maria.update_columns(followers_count: 3)

      expect(SocialCounts.refresh_all!).to be >= 3
      expect(post_record.reload).to have_attributes(likes_count: 1, comments_count: 2, saves_count: 0)
      expect(top.reload.replies_count).to eq(1)
      expect(maria.reload.followers_count).to eq(1)
      expect(fan.profile.reload.following_count).to eq(1)
      expect(SocialCounts.refresh_all!).to eq(0)
    end

    it "runs from the schedule" do
      expect(YAML.load_file(Rails.root.join("config/schedule.yml")).dig("social_counts", "class")).to eq("SocialCountsJob")
      expect { SocialCountsJob.new.perform }.not_to raise_error
    end
  end

  describe "deleting an account" do
    it "takes its follows, likes, saves and comments, fixes the counts and forgets the notices" do
      post_record = publish_post(maria, caption: "One")
      Engagement.follow!(fan, maria)
      Engagement.like!(post_record, fan)
      Engagement.save!(post_record, fan)
      top = PostComments.create!(post_record, user: fan, body: "Hello")
      PostComments.create!(post_record, user: maria.user, body: "Hi!", reply_to: top)
      expect(maria.user.notifications.count).to eq(3)

      fan.destroy!

      expect(Follow.count + PostLike.count + PostSave.count + Comment.count).to eq(0)
      expect(post_record.reload).to have_attributes(likes_count: 0, saves_count: 0, comments_count: 0)
      expect(maria.reload.followers_count).to eq(0)
      expect(maria.user.notifications.count).to eq(0)
    end
  end
end
