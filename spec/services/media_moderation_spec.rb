require "rails_helper"

# CREATOR_PAGES.md §9: each photo is checked before anyone else sees it.
RSpec.describe MediaModeration do
  describe ".build" do
    it "cannot bypass Rekognition in production and never calls it locally" do
      expect(described_class.build(env: "production", setting: nil)).to be_a(MediaModeration::Rekognition)
      expect(described_class.build(env: "production", setting: "off")).to be_a(MediaModeration::Rekognition)
      expect(described_class.build(env: "development", setting: "rekognition")).to be_a(MediaModeration::AllowAll)
      expect(described_class.build(env: "test", setting: nil)).to be_a(MediaModeration::AllowAll)
    end
  end

  describe MediaModeration::Rekognition do
    let(:client) { Aws::Rekognition::Client.new(stub_responses: true, region: "us-east-1") }
    let(:checker) { described_class.new(client: client) }

    before { allow(checker).to receive(:jpeg).and_return("image") }

    it "counts a timeout and blocks the next attempt at the limit" do
      allow(RekognitionUsage).to receive(:attempt_limit).and_return(1)
      client.stub_responses(:detect_moderation_labels, Timeout::Error)
      expect { checker.check("photo") }.to raise_error(Timeout::Error)
      expect { checker.check("photo") }.to raise_error(RekognitionUsage::Exhausted)
      expect(client.api_requests.size).to eq(1)
    end

    it "sends nothing when the counter cannot be written" do
      allow(RekognitionUsage).to receive(:reserve!).and_raise(ActiveRecord::StatementInvalid)
      expect { checker.check("photo") }.to raise_error(ActiveRecord::StatementInvalid)
      expect(client.api_requests).to be_empty
    end
  end

  describe MediaModeration::Rekognition, if: PhotoFixtures.imagemagick? do
    let(:dir) { Pathname(Dir.mktmpdir("moderation-spec")) }
    let(:photo) do
      source = PhotoFixtures.make(dir.join("photo.jpg"), "-size", "400x300", "gradient:white-black")
      master = dir.join("master.webp").to_s
      ImageProcessing::MiniMagick.source(source.to_s).convert("webp").call(destination: master)
      master
    end
    let(:client) { Aws::Rekognition::Client.new(stub_responses: true, region: "us-east-1") }

    after { FileUtils.rm_rf(dir) }

    def labels(*list)
      client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0",
        moderation_labels: list.map { |name, parent, confidence| { name: name, parent_name: parent, confidence: confidence } } })
    end

    it "holds a photo with a label in a held category at 80% or more, and says why" do
      labels([ "Graphic Violence", "Violence", 92.3 ])

      verdict = described_class.new(client: client).check(photo)

      expect(verdict[:decision]).to eq(:hold)
      expect(verdict[:labels]).to eq([ { "name" => "Graphic Violence", "parent" => "Violence", "confidence" => 92.3 } ])
    end

    it "lets through low-confidence labels and categories it doesn't hold" do
      labels([ "Explicit", "", 55.0 ], [ "Alcoholic Beverages", "Alcohol", 98.0 ])

      expect(described_class.new(client: client).check(photo)[:decision]).to eq(:ok)
    end

    it "does not interpret a partial label as a clean result" do
      client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence" } ] })
      expect { described_class.new(client: client).check(photo) }.to raise_error(ChildSafety::Unavailable)
    end

    it "requires a complete response even when there are no flags" do
      [ { moderation_model_version: "7.0" }, { moderation_labels: [] } ].each do |result|
        client.stub_responses(:detect_moderation_labels, result)
        expect { described_class.new(client: client).check(photo) }.to raise_error(ChildSafety::Unavailable)
      end
    end

    it "sends Rekognition a JPEG, which is what it reads" do
      labels
      sent = nil
      client.stub_responses(:detect_moderation_labels, lambda { |context|
        sent = context.params.dig(:image, :bytes)
        { moderation_model_version: "7.0", moderation_labels: [] }
      })

      described_class.new(client: client).check(photo)

      expect(sent.b).to start_with("\xFF\xD8\xFF".b)
    end
  end
end
