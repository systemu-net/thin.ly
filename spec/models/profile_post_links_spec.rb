require "rails_helper"

RSpec.describe Profile, type: :model do
  describe "post links on handle changes" do
    let(:owner) { create(:user, email: "brandteam@microsoft.com", email_verified_at: Time.current) }
    let(:profile) { make_poster(owner, handle: "studio.news") }

    it "refreshes the cached handle before creating links for drafts loaded before a rename" do
      drafts = Array.new(2) { profile.posts.create!(user: owner, caption: "News") }
      drafts.each { |post| expect(post.profile.handle).to eq("studio.news") }
      renamed = Profile.find(profile.id)
      renamed.update!(handle: "studio-new")

      drafts.first.publish!
      drafts.last.schedule!(1.day.from_now)

      drafts.each do |post|
        expect(post.link.reload.original_url).to eq("#{renamed.public_url}/p/#{post.code}")
        expect(post.page_url).to eq(post.link.original_url)
      end
    end

    it "keeps the same short URL and QR tracking through approval and withdrawal" do
      post = publish_post(profile, photos: 0)
      link = post.link
      link.update!(governance_enabled: true)
      scan = create(:click, link: link, source: "qr")
      short_url = post.short_url

      claim = BrandClaim.apply!(owner, "microsoft")
      resolver = instance_double(CustomDomains::Resolver, txt: [ claim.dns_value ])
      allow(CustomDomains::Resolver).to receive(:new).and_return(resolver)
      claim.verify!
      claim.decide!(create(:user, role: "admin"), "approve", "Verified ownership")

      expect(profile.reload.handle).to eq("microsoft")
      expect(link.reload.resolve_destination).to eq("#{profile.public_url}/p/#{post.code}")
      expect(post.reload.short_url).to eq(short_url)

      BrandClaim.withdraw_for!(profile)

      expect(profile.reload.handle).not_to eq("microsoft")
      expect(link.reload.resolve_destination).to eq("#{profile.public_url}/p/#{post.code}")
      expect(post.reload).to have_attributes(link_id: link.id, code: link.lookup_code, short_url: short_url, status: "published")
      expect(link).to have_attributes(governance_enabled: true, clicks_count: 1)
      expect(link.clicks.qr_scans).to contain_exactly(scan)
      expect(link.destination_histories.current.sole.destination_url).to eq(post.page_url)
    end

    it "refreshes scheduled and archived posts without overriding a paused redirect" do
      scheduled = waiting_post(profile, at: 1.day.from_now)
      archived = publish_post(profile, photos: 0)
      archived.archive!
      archived.link.update!(state: "paused", paused_redirect_url: "https://example.org/paused")

      profile.update!(handle: "new-studio")

      expect(scheduled.reload).to be_scheduled
      expect(scheduled.link.resolve_destination).to eq(scheduled.page_url)
      expect(archived.reload).to be_archived
      expect(archived.link.original_url).to eq(archived.page_url)
      expect(archived.link.resolve_destination).to eq("https://example.org/paused")
    end

    it "leaves custom destinations and independent links to the old page alone" do
      post = publish_post(profile, photos: 0)
      original = post.page_url
      independent = create(:link, user: owner, original_url: original)
      custom = "https://example.org#{post.page_path}"
      post.link.update_destination!(custom, user: owner)

      profile.update!(handle: "new-studio")

      expect(post.link.reload.original_url).to eq(custom)
      expect(independent.reload.original_url).to eq(original)
    end
  end
end
