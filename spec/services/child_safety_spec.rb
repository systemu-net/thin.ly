require "rails_helper"

RSpec.describe ChildSafety do
  describe "production intake" do
    let(:primary) { create(:user, role: "admin") }
    let(:backup) { create(:user, role: "admin") }
    let(:settings) do
      {
        "MEDIA_BUCKET" => "creator-store", "MEDIA_UPLOADS_ENABLED" => "true",
        "MEDIA_MODERATION" => "rekognition", "CHILD_SAFETY_PROVIDER" => "hive_combined",
        "HIVE_CSA_API_KEY" => "dummy", "HIVE_CSA_PROJECT_ID" => "test-project",
        "CHILD_SAFETY_EMAIL" => "safety@example.org", "CHILD_SAFETY_ADMIN_IDS" => "#{primary.id},#{backup.id}",
        "CHILD_SAFETY_BUCKET" => "separate-vault", "CHILD_SAFETY_RUNBOOK_APPROVED" => "true",
        "CHILD_SAFETY_KMS_KEY_ARN" => "arn:aws:kms:us-east-1:123456789012:key/test-key"
      }
    end

    before do
      stub_const("ENV", ENV.to_h.merge(settings))
      allow(Rails.env).to receive(:production?).and_return(true)
    end

    it "requires explicit activation, independent of the social flags and storage" do
      expect(MediaStorage.photo_uploads_enabled?).to be(true)
      (settings.keys - [ "MEDIA_MODERATION" ]).each do |key|
        ENV.delete(key)
        expect(MediaStorage.photo_uploads_enabled?).to be(false), "missing #{key}"
        ENV[key] = settings[key]
      end
      ENV["MEDIA_MODERATION"] = "off"
      expect(MediaStorage.configured?).to be(true)
      expect(MediaStorage.photo_uploads_enabled?).to be(false)
    end

    it "requires two distinct current admins, a real contact format and a separate vault" do
      ENV["CHILD_SAFETY_EMAIL"] = "a@example.org,b@example.org"
      ENV["CHILD_SAFETY_BUCKET"] = ENV["MEDIA_BUCKET"]
      ENV["CHILD_SAFETY_ADMIN_IDS"] = "#{primary.id},#{primary.id}"
      expect(described_class.blockers).to contain_exactly("CHILD_SAFETY_EMAIL", "CHILD_SAFETY_ADMIN_IDS", "CHILD_SAFETY_BUCKET")
      ENV.update(settings)
      backup.update!(role: "member")
      expect(MediaStorage.photo_uploads_enabled?).to be(false)
    end

    it "accepts only an explicit pilot without Hive, and retains all other safeguards" do
      creator = make_poster.user
      creator.profile.enable_feature!(:photo_uploads)
      ENV.delete("HIVE_CSA_API_KEY")
      ENV.delete("HIVE_CSA_PROJECT_ID")
      ENV["MEDIA_REGION"] = "us-east-1"
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
      ENV["CHILD_SAFETY_PROVIDER"] = "manual"
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
      expect { described_class.check("unused") }.to raise_error(ChildSafety::Unavailable)

      ENV["CHILD_SAFETY_PROVIDER"] = "manual_review"
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
      expect(MediaStorage.photo_uploads_enabled?).to be(false)
      expect(described_class.check("unused")).to eq(:manual_review)
      %w[MEDIA_UPLOADS_ENABLED MEDIA_BUCKET MEDIA_REGION CHILD_SAFETY_EMAIL CHILD_SAFETY_ADMIN_IDS
         CHILD_SAFETY_BUCKET CHILD_SAFETY_KMS_KEY_ARN CHILD_SAFETY_RUNBOOK_APPROVED].each do |key|
        value = ENV.delete(key)
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false), "missing #{key}"
        ENV[key] = value
      end
      ENV["MEDIA_MODERATION"] = "off"
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
    end

    it "requires Hive, Rekognition and a personal upload grant in hybrid mode" do
      creator = make_poster.user
      ENV.update("CHILD_SAFETY_PROVIDER" => "hybrid", "MEDIA_REGION" => "us-east-1",
                 "CREATOR_FEATURES" => "posts,photo_uploads,photo_auto_approval")
      expect(MediaStorage.photo_uploads_enabled?).to be(false)
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
      expect { creator.profile.enable_feature!(:photo_auto_approval) }.to raise_error(ArgumentError)
      creator.profile.enable_feature!(:photo_uploads)
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
      expect(creator.profile.feature?(:photo_auto_approval)).to be(false)
      creator.profile.enable_feature!(:photo_auto_approval)
      %w[HIVE_CSA_PROJECT_ID HIVE_CSA_API_KEY MEDIA_REGION CHILD_SAFETY_RUNBOOK_APPROVED].each do |key|
        value = ENV.delete(key)
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false), "missing #{key}"
        ENV[key] = value
      end
      ENV["MEDIA_MODERATION"] = "off"
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
      creator.profile.disable_feature!(:photo_uploads)
      expect(creator.profile.feature?(:photo_auto_approval)).to be(false)
    end

    it "ignores a global pilot flag and requires an approved creator with posts enabled" do
      creator = create(:user)
      ENV.update("CHILD_SAFETY_PROVIDER" => "manual_review", "MEDIA_REGION" => "us-east-1",
                 "CREATOR_FEATURES" => "posts,members,photo_uploads")
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
      creator.profile.enable_feature!(:photo_uploads)
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
      ENV["CREATOR_FEATURES"] = ""
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
      creator.profile.enable_feature!(:posts)
      creator.update!(onboarding: "fan")
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
    end
  end

  it "never calls a matching service from local development or tests" do
    expect(ChildSafety::HiveCombined).not_to receive(:new)
    expect(described_class.check("unused")).to eq(:clear)
  end

  describe ChildSafety::HiveCombined do
    subject(:checker) { described_class.new(key: "test", project: "123") }
    let(:file) do
      { fileType: "image", reasons: [], classifierPrediction: { csam_classifier: { csam: 0.01, pornography: 0.01, other: 0.98 } } }
    end
    let(:output) { { file: file, hashes: [] } }
    let(:input) { { project_id: 123, id: "sample-task" } }
    let(:entries) { [ { status: { code: 200, message: "SUCCESS" }, response: { input: input, output: output } } ] }
    let(:result) { double(code: "200", body: { status: entries }.to_json) }

    before { allow(checker).to receive(:submit).and_return(result) }

    it "accepts only a complete clean result and holds ordinary adult content" do
      expect(checker.check("example")).to eq(:clear)
      file[:classifierPrediction][:csam_classifier] = { csam: 0.01, pornography: 0.98, other: 0.01 }
      allow(result).to receive(:body).and_return({ status: entries }.to_json)
      expect(checker.check("example")).to eq(:hold)
    end

    it "sends a normalized file to the fixed HTTPS endpoint without a creator identifier" do
      allow(checker).to receive(:submit).and_call_original
      client = Net::HTTP.new("api.thehive.ai", 443, nil)
      expect(Net::HTTP).to receive(:new).with("api.thehive.ai", 443, nil).and_return(client)
      expect(client).to receive(:request) do |request|
        expect(client.use_ssl?).to be(true)
        expect(request.path).to eq("/api/v2/task/sync")
        expect(request["Authorization"]).to eq("Token test")
        expect(request.content_type).to eq("multipart/form-data")
        result
      end
      Tempfile.create { |io| expect(checker.check(io.path)).to eq(:clear) }
    end

    it "does not treat a positive hash with no classifier as a clean answer" do
      file.merge!(reasons: [ "matched" ], classifierPrediction: nil)
      output[:hashes] = [ { hashSet: "test" } ]
      allow(result).to receive(:body).and_return({ status: entries }.to_json)
      expect(checker.check("example")).to eq(described_class::Signal.new(:match, "sample-task"))
    end

    it "escalates a classifier-only signal" do
      file[:reasons] = [ "csam" ]
      allow(result).to receive(:body).and_return({ status: entries }.to_json)
      expect(checker.check("example").kind).to eq(:classifier)
    end

    it "never accepts partial, failed, conflicting, wrong-project or unclassified results" do
      bad = [ {}, { status: entries + [ nil ] }, { status: [] }, { status: [ { status: { code: 500 } } ] } ]
      [ { classifierPrediction: nil }, { fileType: "video" }, { reasons: [ "error" ] },
        { classifierPrediction: { csam_classifier: { csam: 0 } } } ].each do |change|
        copy = entries.deep_dup
        copy.first.dig(:response, :output, :file).merge!(change)
        bad << { status: copy }
      end
      input[:project_id] = 777
      bad << { status: entries }
      bad.each do |data|
        allow(result).to receive(:body).and_return(data.to_json)
        expect { checker.check("example") }.to raise_error(ChildSafety::Unavailable)
      end
    end

    it "does not leak a redirect, bad body or timeout into errors" do
      allow(result).to receive(:code).and_return("302")
      expect { checker.check("example") }.to raise_error(ChildSafety::Unavailable)
      allow(result).to receive_messages(code: "200", body: "private data")
      expect { checker.check("example") }.to raise_error(ChildSafety::Unavailable) { |e| expect(e.cause).to be_nil }
      allow(checker).to receive(:submit).and_raise(Net::ReadTimeout, "private data")
      expect { checker.check("example") }.to raise_error(ChildSafety::Unavailable, "Photo check unavailable")
    end
  end
end
