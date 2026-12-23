require "rails_helper"

RSpec.describe AvatarUploads do
  let(:signup) { 3.days.ago.change(usec: 0) }

  def photo = Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/test_avatar.jpg"), "image/jpeg")

  # An account made at `signup`, saved again at `saved_again`, whose stored
  # photo file was last written at `written`.
  def account(written:, saved_again: written, **attributes)
    user = create(:user, **attributes)
    user.update_columns(created_at: signup, updated_at: saved_again, avatar_uploaded_at: attributes[:avatar_uploaded_at])
    written_at(user, written)
    user
  end

  def written_at(user, time) = File.utime(time.to_time, time.to_time, user.avatar.path)

  def cached_folders
    root = File.expand_path(AvatarUploader.new.cache_dir.to_s, AvatarUploader.new.root.to_s)
    Dir.glob(File.join(root, "*"))
  end

  it "marks a photo uploaded after signup, at the time it was stored" do
    user = account(avatar: photo, written: signup + 2.days)

    expect(described_class.backfill!).to include(checked: 1, marked: 1, pattern: 0, failed: [])
    expect(user.reload.avatar_uploaded_at).to be_within(1.second).of(signup + 2.days)
  end

  it "leaves the pattern stored as the account was made" do
    user = create(:user, :with_generated_avatar)
    user.update_columns(created_at: signup, updated_at: signup + 1.day)
    written_at(user, signup + 2.seconds)

    expect(described_class.backfill!).to include(checked: 1, marked: 0, pattern: 1)
    expect(user.reload.avatar_uploaded_at).to be_nil
  end

  it "knows the pattern even when its file was written again later, and cleans up after comparing" do
    user = create(:user, :with_generated_avatar)
    user.update_columns(created_at: signup, updated_at: signup + 1.day)
    written_at(user, signup + 1.day)
    before = cached_folders

    expect(described_class.backfill!).to include(checked: 1, marked: 0, pattern: 1)
    expect(user.reload.avatar_uploaded_at).to be_nil
    expect(cached_folders).to match_array(before)
  end

  it "reads only accounts that could have uploaded: saved again after signup, with a photo and no mark" do
    account(avatar: photo, written: signup + 2.days, saved_again: signup) # never saved again
    account(avatar: photo, written: signup + 2.days, avatar_uploaded_at: 1.day.ago)
    create(:user).update_columns(created_at: signup, updated_at: signup + 1.day) # no photo at all

    expect(described_class).not_to receive(:written_at)
    expect(described_class.backfill!).to include(checked: 0, marked: 0)
  end

  it "counts a file that isn't there and goes on to the next" do
    gone = account(avatar: photo, written: signup + 2.days)
    File.delete(gone.avatar.path)
    kept = account(avatar: photo, written: signup + 2.days)

    expect(described_class.backfill!).to include(checked: 2, marked: 1, missing: 1)
    expect(kept.reload.avatar_uploaded_at).to be_present
  end

  it "notes an account it couldn't check and goes on" do
    broken = account(avatar: photo, written: signup + 2.days)
    fine = account(avatar: photo, written: signup + 2.days)
    allow(described_class).to receive(:verdict).and_call_original
    allow(described_class).to receive(:verdict).with(having_attributes(id: broken.id)).and_raise(Errno::EACCES)

    result = described_class.backfill!
    expect(result).to include(checked: 2, marked: 1)
    expect(result[:failed]).to eq([ "user #{broken.id} (Errno::EACCES: Permission denied)" ])
    expect(fine.reload.avatar_uploaded_at).to be_present
  end

  it "reads S3's Last-Modified for a file kept there" do
    stored = Time.zone.parse("2026-10-02 14:00:00")
    on_s3 = ->(value) { double(file: double(exists?: true, attributes: { last_modified: value })) }

    expect(described_class.written_at(on_s3.call(stored))).to eq(stored)
    expect(described_class.written_at(on_s3.call(stored.httpdate))).to eq(stored)
    expect(described_class.written_at(double(file: double(exists?: false)))).to be_nil
  end
end
