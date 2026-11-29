require "rails_helper"

# The background side of posts (CREATOR_PAGES.md, phase 2).
RSpec.describe "Post jobs" do
  let(:profile) { make_poster }
  let(:creator) { profile.user }

  describe PostAltTextJob do
    it "fills in missing alt text and never replaces the creator's words" do
      post = publish_post(profile, photos: 2)
      written, missing = post.photos.to_a
      written.update!(alt_text: "My words")
      allow(PostCopilot).to receive(:configured?).and_return(true)
      copilot = instance_double(PostCopilot)
      allow(PostCopilot).to receive(:new).with(user: creator).and_return(copilot)
      expect(copilot).to receive(:describe).with([ missing ]).and_return(missing.id => "A cat on a windowsill")

      described_class.perform_now(post.id)

      expect(written.reload.alt_text).to eq("My words")
      expect(missing.reload.alt_text).to eq("A cat on a windowsill")
    end
  end

  describe MediaCleanupJob do
    it "deletes photos never posted after two days, and keeps posted ones" do
      allow(MediaStorage.backend).to receive(:delete)
      stale = ready_photo(creator, created_at: 3.days.ago)
      fresh = ready_photo(creator)
      posted = publish_post(profile).photos.first
      posted.update_columns(created_at: 3.days.ago)

      described_class.new.perform

      expect(MediaAsset.exists?(stale.id)).to be(false)
      expect(MediaAsset.exists?(fresh.id)).to be(true)
      expect(MediaAsset.exists?(posted.id)).to be(true)
    end

    it "keeps a page's cover photo, which is never in a post" do
      allow(MediaStorage.backend).to receive(:delete)
      cover = ready_photo(creator, created_at: 3.days.ago)
      profile.update!(cover_media_asset: cover)

      described_class.new.perform

      expect(MediaAsset.exists?(cover.id)).to be(true)
    end
  end
end
