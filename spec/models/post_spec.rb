# == Schema Information
#
# Table name: posts
#
#  id                       :bigint           not null, primary key
#  ask_for_support          :boolean          default(FALSE), not null
#  aspect                   :string           default("4:5"), not null
#  audience                 :string           default("public"), not null
#  caption                  :text
#  code                     :string
#  comments_count           :integer          default(0), not null
#  comments_mode            :string           default("everyone"), not null
#  likes_count              :integer          default(0), not null
#  members_notified_at      :datetime
#  members_notified_through :bigint
#  photos_count             :integer          default(0), not null
#  pinned_at                :datetime
#  public_preview           :string(160)
#  published_at             :datetime
#  saves_count              :integer          default(0), not null
#  schedule_when_ready_at   :datetime
#  scheduled_at             :datetime
#  show_support_count       :boolean          default(FALSE), not null
#  status                   :string           default("draft"), not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  link_id                  :bigint
#  min_tier_id              :bigint
#  profile_id               :bigint           not null
#  user_id                  :bigint           not null
#
# Indexes
#
#  index_posts_due                        (scheduled_at) WHERE ((status)::text = 'scheduled'::text)
#  index_posts_on_code                    (code) UNIQUE WHERE (code IS NOT NULL)
#  index_posts_on_link_id                 (link_id) UNIQUE
#  index_posts_on_min_tier_id             (min_tier_id)
#  index_posts_on_profile_status_updated  (profile_id,status,updated_at)
#  index_posts_on_user_id                 (user_id)
#  index_posts_published_grid             (profile_id,published_at DESC,id DESC) WHERE ((status)::text = 'published'::text)
#
# Foreign Keys
#
#  fk_rails_...  (link_id => links.id) ON DELETE => nullify
#  fk_rails_...  (min_tier_id => membership_tiers.id) ON DELETE => nullify
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
require "rails_helper"

# CREATOR_PAGES.md §1–2 and §8, phase 2.
RSpec.describe Post, type: :model do
  let(:profile) { make_poster }
  let(:user) { profile.user }

  def draft(caption: "Morning light", photos: 1)
    post = profile.posts.create!(user: user, caption: caption)
    photos.times { |index| ready_photo(user, post: post, position: index) }
    post.update_columns(photos_count: photos)
    post.photos.reset
    post
  end

  describe "#publish!" do
    it "gives the post its own short link, whose code is the post's address" do
      post = draft

      post.publish!

      expect(post).to be_published
      expect(post.published_at).to be_present
      expect(post.link).to be_present
      expect(post.code).to eq(post.link.lookup_code)
      expect(post.link.original_url).to eq("#{profile.public_url}/p/#{post.code}")
      expect(post.link.title).to eq("Post: Morning light")
      expect(post.link.user).to eq(user)
    end

    it "keeps the first publish time when a post comes back from the archive" do
      post = draft
      post.publish!(at: 3.days.ago)
      first = post.published_at

      post.archive!
      post.restore!

      expect(post.reload.published_at).to be_within(1.second).of(first)
    end

    it "publishes text without a photo or an alt text job" do
      post = draft(photos: 0)
      expect(PostAltTextJob).not_to receive(:perform_later)
      post.publish!
      expect(post.reload).to be_published
      expect(post.short_url).to end_with("/#{post.code}")
    end

    it "won't publish empty content or bypass photo preparation with a caption" do
      expect { draft(photos: 0, caption: "  \n").publish! }.to raise_error(ActiveRecord::RecordInvalid, /Write a post or add a photo/)

      post = draft
      post.photos.first.update!(status: "processing")
      expect { post.reload.publish! }.to raise_error(ActiveRecord::RecordInvalid, /still being prepared/)

      post.photos.first.update!(status: "held")
      expect { post.reload.publish! }.to raise_error(ActiveRecord::RecordInvalid, /waiting for a review/)
      expect(post.reload.link).to be_nil
    end

    it "asks for alt text for photos posted without any" do
      post = draft
      expect(PostAltTextJob).to receive(:perform_later).with(post.id)

      post.publish!
    end
  end

  describe "#schedule!" do
    it "only takes a time in the future" do
      post = draft

      expect { post.schedule!(1.minute.ago) }.to raise_error(ActiveRecord::RecordInvalid, /must be in the future/)

      post.reload.schedule!(2.hours.from_now)
      expect(post).to be_scheduled
      expect(post.code).to be_present
    end
  end

  describe "pins" do
    it "pins up to three published posts" do
      posts = Array.new(4) { |index| publish_post(profile, caption: "Post #{index}") }
      posts.first(3).each(&:pin!)

      expect { posts.last.pin! }.to raise_error(ArgumentError, /up to 3/)
      expect { draft.pin! }.to raise_error(ArgumentError, /Only a published post/)

      posts.first.archive!
      expect(posts.first.reload).not_to be_pinned
      posts.last.pin!
      expect(posts.last.reload).to be_pinned
    end
  end

  describe "#tags" do
    it "takes #tags from the caption, lowercase and once each" do
      post = draft(caption: "New mugs! #Ceramics #ceramics #café and a#b, &#39; #42 #studio_life")

      expect(post.tags.pluck(:name)).to contain_exactly("ceramics", "café", "studio_life")

      post.update!(caption: "Just #ceramics now")
      expect(post.reload.tags.pluck(:name)).to eq([ "ceramics" ])
      expect(Tag.where(name: "ceramics").count).to eq(1)
    end
  end

  it "deletes its photos with it and keeps its link" do
    post = publish_post(profile, photos: 2)
    link = post.link
    allow(MediaStorage.backend).to receive(:delete)

    post.destroy!

    expect(MediaAsset.where(post_id: post.id)).to be_empty
    expect(link.reload).to be_present
  end
end
