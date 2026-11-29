require "rails_helper"

# config/initializers/carrierwave.rb. Development used to write uploads to the
# real S3 bucket, where keys built from local ids could land on production files.
RSpec.describe UploadStorage do
  describe ".local?" do
    it "keeps development uploads on this machine unless S3 is asked for" do
      expect(described_class.local?(env: "development", setting: nil)).to be(true)
      expect(described_class.local?(env: "development", setting: "")).to be(true)
      expect(described_class.local?(env: "development", setting: " S3 ")).to be(false)
    end

    it "always uses the real bucket in production, whatever the setting" do
      expect(described_class.local?(env: "production", setting: nil)).to be(false)
      expect(described_class.local?(env: "production", setting: "local")).to be(false)
    end

    it "never lets a test run reach S3" do
      expect(described_class.local?(env: "test", setting: "s3")).to be(true)
    end
  end

  it "keeps test files apart from development ones" do
    expect(described_class.root(env: "test")).to eq(Rails.root.join("tmp/uploads-test"))
    expect(described_class.root(env: "development")).to eq(Rails.root.join("public"))
  end

  describe "every kind of upload follows it" do
    it "stores avatars and QR codes as files in that folder" do
      expect(AvatarUploader.storage).to eq(CarrierWave::Storage::File)
      expect(QrCodeUploader.storage).to eq(CarrierWave::Storage::File)
      expect(AvatarUploader.new.root).to eq(described_class.root.to_s)
    end

    it "keeps page-builder images on this machine" do
      expect(S3Uploads.local?).to be(true)
      expect(S3Uploads.configured?).to be(true)
    end

    it "keeps creator-page photos local even when a media bucket is set" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("MEDIA_BUCKET").and_return("thinly-media")

      expect(MediaStorage.build).to be_a(MediaStorage::Local)

      allow(described_class).to receive(:local?).and_return(false)
      expect(MediaStorage.build).to be_a(MediaStorage::S3)
    end
  end
end
