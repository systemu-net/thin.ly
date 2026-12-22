require "rails_helper"

RSpec.describe "Creator photo safety" do
  let(:dir) { Pathname(Dir.mktmpdir("photo-spec")) }
  let(:storage) { MediaStorage::Local.new(dir.join("store")) }
  let(:creator) { create(:user) }
  let(:photo) { PhotoFixtures.make(dir.join("sample.jpg"), "-size", "200x150", "xc:gray") }
  let(:asset) do
    creator.media_assets.create!(status: "uploaded", content_type: "image/jpeg", byte_size: File.size(photo)).tap do |record|
      storage.write(record.upload_key, File.binread(photo))
    end
  end
  let(:signal) { ChildSafety::HiveCombined::Signal.new(:match, "sample-task") }
  let(:vault) { instance_double(ChildSafety::Vault) }
  let(:kms) { "arn:aws:kms:us-east-1:123456789012:key/test-key" }

  before do
    stub_const("ENV", ENV.to_h.merge("CHILD_SAFETY_EMAIL" => "pager@example.org",
      "CHILD_SAFETY_BUCKET" => "test-vault", "CHILD_SAFETY_KMS_KEY_ARN" => kms))
    MediaStorage.backend = storage
  end

  after do
    MediaStorage.backend = nil
    FileUtils.rm_rf(dir)
  end

  it "schedules recovery independently of the daily upload cleanup" do
    entry = YAML.load_file(Rails.root.join("config/schedule.yml")).fetch("media_safety_recovery")
    expect(entry).to include("class" => MediaSafetyRecoveryJob.name, "cron" => "*/2 * * * *", "queue" => "default")
  end

  describe "deferred deletion" do
    let(:upload) { creator.media_assets.create!(status: "processing", content_type: "image/jpeg", byte_size: 10) }

    before { storage.write(upload.upload_key, "test bytes") }

    it "leaves no cleanup work if deletion rolls back" do
      MediaAsset.transaction(requires_new: true) do
        upload.destroy!
        raise ActiveRecord::Rollback
      end

      expect(MediaFileCleanup.exists?(media_asset_id: upload.id)).to be(false)
      expect(MediaAsset.exists?(upload.id)).to be(true)
      expect(storage.head(upload.upload_key)).to be_present
    end

    it "skips the original if a safety case opened while deletion was deferred" do
      pending = MediaAsset.find(upload.id)
      allow(MediaAsset).to receive(:with_processing_lock).and_return(nil)
      upload.destroy!
      expect(MediaFileCleanup.exists?(media_asset_id: upload.id)).to be(true)
      incident = MediaSafetyCase.open!(pending, signal)
      allow(MediaAsset).to receive(:with_processing_lock).and_call_original

      MediaSafetyRecoveryJob.new.perform
      expect(MediaFileCleanup.exists?(media_asset_id: upload.id)).to be(false)
      expect(incident.reload.source_removed_at).to be_nil
      expect(storage.head(upload.upload_key)).to be_present
    end

    it "retains the keys across a storage failure and retries after the asset is gone" do
      key = upload.variant_key("w320")
      storage.write(key, "variant")
      upload.update!(variants: { "w320" => { "key" => key } })
      allow(storage).to receive(:delete).and_raise(IOError)
      upload.destroy!
      expect(MediaFileCleanup.exists?(media_asset_id: upload.id)).to be(true)
      allow(storage).to receive(:delete).and_call_original

      2.times { MediaSafetyRecoveryJob.new.perform }
      expect(storage.head(upload.upload_key)).to be_nil
      expect(storage.head(key)).to be_nil
      expect(MediaFileCleanup.exists?(media_asset_id: upload.id)).to be(false)
    end
  end

  it "binds the file size, type and write-once precondition in the S3 signature" do
    s3 = MediaStorage::S3.new(bucket: "test-bucket", region: "us-east-1")
    allow(s3).to receive(:client).and_return(Aws::S3::Client.new(region: "us-east-1", stub_responses: true))
    target = s3.upload_target("media/uploads/test", content_type: "image/jpeg", byte_size: 500)
    expect(target[:headers]).to include("If-None-Match" => "*")
    headers = URI.decode_www_form(URI(target[:url]).query).to_h.fetch("X-Amz-SignedHeaders")
    expect(headers.split(";")).to include("content-type", "content-length", "if-none-match")
  end

  it "requires a protected KMS-encrypted version before accepting a vault write" do
    client = Aws::S3::Client.new(stub_responses: true, region: "us-east-1")
    sink = ChildSafety::Vault.new(client: client)
    incident = MediaSafetyCase.new(id: 2, media_asset_id: 3, user_id: 1, created_at: Time.current)
    Tempfile.create do |file|
      expect { sink.preserve!(incident, file.path) }.to raise_error(ChildSafety::Unavailable)
      client.stub_responses(:put_object, { version_id: "v1", server_side_encryption: "aws:kms", ssekms_key_id: kms })
      sink.preserve!(incident, file.path)
      expect(client.api_requests.last[:params]).to include(bucket: "test-vault", key: "incidents/2/source",
        server_side_encryption: "aws:kms", ssekms_key_id: kms, object_lock_legal_hold_status: "ON")
    end
  end

  describe "worker", if: PhotoFixtures.imagemagick? do
    before do
      creator # Send the account welcome email before counting alerts.
      ActionMailer::Base.deliveries.clear
      allow(ChildSafety::Vault).to receive(:new).and_return(vault)
      allow(ChildSafety).to receive(:check).and_return(signal)
    end

    def process
      MediaProcessJob.new.perform(asset.id)
    end

    it "writes no variants when deletion wins during processing" do
      allow(ChildSafety).to receive(:check) do
        MediaAsset.find(asset.id).destroy!
        :clear
      end
      expect(storage).not_to receive(:upload)
      process
      expect(MediaAsset.exists?(asset.id)).to be(false)
    end

    it "places newly processed photos using the latest audience" do
      allow(ChildSafety).to receive(:check) do
        MediaAsset.find(asset.id).move_to!("private")
        :clear
      end
      process
      expect(asset.reload).to be_ready
      expect(asset.variants.values.pluck("key")).to all(start_with("media/private/"))
    end

    it "cannot publish from a queued job during a pause or check outage" do
      allow(MediaStorage).to receive(:photo_uploads_enabled?).and_return(false)
      expect { process }.to raise_error(ChildSafety::Unavailable)
      expect(asset.reload.status).to eq("uploaded")
      allow(MediaStorage).to receive(:photo_uploads_enabled?).and_return(true)
      allow(ChildSafety).to receive(:check).and_raise(ChildSafety::Unavailable)
      expect { process }.to raise_error(ChildSafety::Unavailable)
      expect(asset.reload.status).to eq("processing")
      expect(asset.api_json).to include(urls: {}, placeholder: nil)
      expect(storage.head(asset.upload_key)).to be_present
    end

    it "never turns unknown verdicts from either check into approval" do
      allow(ChildSafety).to receive(:check).and_return(nil, :clear)
      allow(MediaModeration.current).to receive(:check).and_return({})
      2.times { expect { process }.to raise_error(ChildSafety::Unavailable) }
      expect(asset.reload.variants).to be_empty
    end

    it "preserves the original once and never generates any preview or ordinary review" do
      expect(MediaModeration.current).not_to receive(:check)
      expect(storage).not_to receive(:upload)
      expect(vault).to receive(:preserve!).once do |incident, path|
        expect(incident.user_id).to eq(creator.id)
        expect(File.binread(path)).to eq(File.binread(photo))
      end
      expect { 2.times { process } }.to change(MediaSafetyCase, :count).by(1)
      expect(asset.reload.api_json).to include(status: "failed", urls: {}, srcset: nil, placeholder: nil, dominant_color: nil)
      expect(asset.api_json.to_json).not_to include("sample-task")
      expect(storage.head(asset.upload_key)).to be_nil
      mail = ActionMailer::Base.deliveries.sole
      expect(mail.to).to eq([ "pager@example.org" ])
      expect(mail.encoded).not_to include("sample-task", asset.token, creator.email)
    end

    it "alerts despite a vault outage, survives deletion and finishes without re-scanning even if uploads stop" do
      allow(vault).to receive(:preserve!).and_raise(ChildSafety::Unavailable)
      expect { process }.to raise_error(ChildSafety::Unavailable)
      expect(ActionMailer::Base.deliveries.size).to eq(1)
      expect(asset.reload.status).to eq("failed")
      asset.destroy!
      expect(storage.head(asset.upload_key)).to be_present
      allow(MediaStorage).to receive(:photo_uploads_enabled?).and_return(false)
      expect(ChildSafety).not_to receive(:check)
      expect(vault).to receive(:preserve!) { |_, path| expect(File.binread(path)).to eq(File.binread(photo)) }
      MediaSafetyCase.sole.update!(created_at: 3.minutes.ago)
      expect(ChildSafety.blockers).to include("overdue incident response")
      MediaSafetyRecoveryJob.new.perform
      expect(MediaSafetyCase.sole.preserved_at).to be_present
      expect(ChildSafety.blockers).not_to include("overdue incident response")
      expect(ActionMailer::Base.deliveries.size).to eq(1)
      expect(storage.head(asset.upload_key)).to be_nil
    end

    it "preserves despite a paging outage and retries only the alert" do
      expect(vault).to receive(:preserve!).once
      ENV.delete("CHILD_SAFETY_EMAIL")
      expect { process }.to raise_error(ChildSafety::Unavailable)
      expect(MediaSafetyCase.sole.preserved_at).to be_present
      expect(storage.head(asset.upload_key)).to be_nil
      ENV["CHILD_SAFETY_EMAIL"] = "pager@example.org"
      process
      expect(MediaSafetyCase.sole.alerted_at).to be_present
    end
  end
end
