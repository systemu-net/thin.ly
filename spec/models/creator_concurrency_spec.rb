require "rails_helper"

# The worker/admin and creator need separate committed views of the same rows.
RSpec.describe "Concurrent creator actions", type: :model do
  self.use_transactional_tests = false

  let!(:creator) { create(:user) }

  after { creator.destroy! }

  it "waits for a takedown to commit before allowing a restore" do
    post = creator.profile.posts.create!(user: creator, caption: "Text", status: "archived", published_at: 1.day.ago)
    report = Report.create!(subject: post, reason: "spam")
    started = Queue.new
    restore = nil
    Report.transaction do
      report.lock!
      post.lock!
      report.update!(status: "actioned")
      restore = Thread.new do
        Post.connection_pool.with_connection do |db|
          started << db.raw_connection.backend_pid
          Post.find(post.id).restore!
        rescue ActiveRecord::RecordInvalid => e
          e.message
        end
      end

      # Commit only when the creator is actually waiting, not after a fixed sleep.
      pid = started.pop(timeout: 5)
      expect(pid).to be_a(Integer)
      Post.uncached do
        Timeout.timeout(5) do
          sleep 0.01 until Post.connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{pid}))")
        end
      end
    end
    expect(restore.value).to include("cannot be republished")
    expect(post.reload).to be_archived
  ensure
    restore&.join
    report&.destroy!
  end

  it "retries a deleted upload after a worker exits without opening a safety case" do
    Dir.mktmpdir do |dir|
      store = MediaStorage::Local.new(dir)
      allow(MediaStorage).to receive(:backend).and_return(store)
      asset = creator.media_assets.create!(content_type: "image/jpeg", byte_size: 10, status: "processing")
      store.write(asset.upload_key, "test bytes")
      MediaAsset.with_processing_lock(asset.id) do
        Thread.new do
          MediaAsset.connection_pool.with_connection do
            MediaAsset.find(asset.id).destroy!
            MediaSafetyRecoveryJob.new.perform
          end
        end.value
        expect(store.head(asset.upload_key)).to be_present
        expect(MediaFileCleanup.exists?(media_asset_id: asset.id)).to be(true)
      end

      MediaSafetyRecoveryJob.new.perform
      expect(store.head(asset.upload_key)).to be_nil
      expect(MediaFileCleanup.exists?(media_asset_id: asset.id)).to be(false)
    end
  end
end
