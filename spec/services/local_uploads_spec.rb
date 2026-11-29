require "rails_helper"

# bin/rails thinly:dev:rebuild_uploads: records made while development kept
# uploads in S3 point at files that are not on this machine.
RSpec.describe LocalUploads do
  let(:user) { create(:user) }
  let!(:qr) { create(:qr_code, user: user, link: create(:link, user: user)) }
  let(:avatar_dir) { UploadStorage.root.join("uploads/user/avatar/#{user.id}") }

  # Other specs leave avatars in tmp/uploads-test, and ids start again from 1
  # whenever the test database is rebuilt, so this user's folder may already
  # hold an old run's file.
  before { FileUtils.rm_rf(avatar_dir) }

  after do
    FileUtils.rm_rf(avatar_dir)
    qr.image.remove!
  end

  it "makes again the avatars and QR codes whose files are not here" do
    user.update_column(:avatar, "avatar.webp")
    FileUtils.rm_f(qr.image.path)
    qr.update_column(:image, "#{qr.link.lookup_code}.png") # older QR codes were PNGs

    result = described_class.rebuild!

    expect(result).to eq(avatars: 1, qr_codes: 1, failed: [])
    expect(File.exist?(user.reload.avatar.path)).to be(true)
    expect(File.exist?(user.avatar.thumb.path)).to be(true)
    expect(qr.reload.read_attribute(:image)).to eq("#{qr.link.lookup_code}.svg")
    expect(File.read(qr.image.path)).to include("<svg")
  end

  it "leaves files that are already here alone" do
    stored = qr.image.path

    expect { described_class.rebuild! }.not_to(change { File.mtime(stored) })
    expect(described_class.rebuild!).to eq(avatars: 0, qr_codes: 0, failed: [])
  end

  it "carries on past a file it cannot make, and says which" do
    user.update_column(:avatar, "avatar.webp")
    allow(JdenticonGenerator).to receive(:new).and_raise("no ImageMagick")

    expect(described_class.rebuild![:failed]).to eq([ "the avatar of user #{user.id} (no ImageMagick)" ])
  end

  it "refuses to run where uploads go to S3" do
    allow(UploadStorage).to receive(:local?).and_return(false)

    expect { described_class.rebuild! }.to raise_error(/not kept on this machine/)
  end
end
