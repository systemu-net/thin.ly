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

    context "with Rekognition for all creators" do
      before do
        primary.verify_email!
        backup.verify_email!
        ENV.update("CHILD_SAFETY_PROVIDER" => "creators_rekognition", "MEDIA_REGION" => "us-east-1",
                   "CREATOR_FEATURES" => "posts,members")
        ENV.delete("HIVE_CSA_PROJECT_ID")
        ENV.delete("HIVE_CSA_API_KEY")
      end

      it "requires explicit activation, confirmed independent paging, the vault and the runbook" do
        creator = create(:user)
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
        %w[MEDIA_UPLOADS_ENABLED MEDIA_BUCKET MEDIA_REGION CHILD_SAFETY_PROVIDER CHILD_SAFETY_EMAIL
           CHILD_SAFETY_ADMIN_IDS CHILD_SAFETY_BUCKET CHILD_SAFETY_KMS_KEY_ARN CHILD_SAFETY_RUNBOOK_APPROVED].each do |key|
          value = ENV.delete(key)
          expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false), "missing #{key}"
          ENV[key] = value
        end
        backup.update!(email: "changed@example.org")
        expect(described_class.blockers.join).to include("independent responders")
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
      end

      it "shows the all-creator policy and blocks a single responder in preflight" do
        stub_const("ARGV", [])
        allow(MediaModeration).to receive(:current).and_return(MediaModeration::Rekognition.new)
        recovery = double(enabled?: true, klass: "MediaSafetyRecoveryJob", cron: "*/2 * * * *")
        allow(Sidekiq::Cron::Job).to receive(:find).with("media_safety_recovery").and_return(recovery)
        preflight = Rails.root.join("deploy/creator-media/check_safety.rb")
        expect { load preflight }.to output(/Global photo intake: enabled.*no personal grants.*no Hive matching/m).to_stdout
        ENV["CHILD_SAFETY_ADMIN_IDS"] = primary.id.to_s
        expect { load preflight }.to raise_error(SystemExit, /independent responders/)
          .and output(/Global photo intake: disabled/).to_stdout
          .and output(/NOT READY/).to_stderr
      end
    end

    context "in Creator Launch Mode" do
      let(:creator) { create(:user) }
      let(:escalation) { "independent@example.org" }

      before do
        primary.verify_email!
        ENV.update("CHILD_SAFETY_PROVIDER" => "creator_launch", "MEDIA_REGION" => "us-east-1",
                   "CREATOR_FEATURES" => "posts,members", "CHILD_SAFETY_FOUNDER_ID" => primary.id.to_s,
                   "CHILD_SAFETY_ADMIN_IDS" => primary.id.to_s, "CHILD_SAFETY_ESCALATION_EMAIL" => escalation)
        ENV.delete("HIVE_CSA_PROJECT_ID")
        ENV.delete("HIVE_CSA_API_KEY")
      end

      it "requires one confirmed admin matching the excluded account, the vault, runbook and master switch" do
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
        %w[CHILD_SAFETY_FOUNDER_ID CHILD_SAFETY_ADMIN_IDS CHILD_SAFETY_BUCKET CHILD_SAFETY_KMS_KEY_ARN
           CHILD_SAFETY_RUNBOOK_APPROVED MEDIA_UPLOADS_ENABLED MEDIA_REGION].each do |key|
          value = ENV.delete(key)
          expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false), "missing #{key}"
          ENV[key] = value
        end
        backup.verify_email!
        [ backup.id.to_s, "#{primary.id},#{backup.id}", "#{primary.id}x" ].each do |ids|
          ENV["CHILD_SAFETY_ADMIN_IDS"] = ids
          expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
          expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
        end
        ENV["CHILD_SAFETY_ADMIN_IDS"] = primary.id.to_s
        primary.update!(email: "changed@example.org")
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
        expect(described_class.contact_for(primary.id)).to eq(escalation)
        primary.verify_email!
        primary.update!(role: "member")
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(false)
        expect(described_class.contact_for(primary.id)).to eq(escalation)
      end

      it "rejects unsafe escalation addresses without changing upload eligibility" do
        expect(described_class.contact_for(creator.id)).to eq("safety@example.org")
        expect(described_class.contact_for(primary.id)).to eq(escalation)
        [ "", "bad", "a@example.org,b@example.org", primary.email.upcase, " SAFETY@example.org " ].each do |value|
          ENV["CHILD_SAFETY_ESCALATION_EMAIL"] = value
          expect(described_class.blockers).to be_empty
          expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
          expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
          expect { described_class.contact_for(primary.id) }.to raise_error(ChildSafety::Unavailable)
        end
      end

      it "can use the confirmed reviewer inbox for other creators but not for conflicts" do
        ENV.delete("CHILD_SAFETY_EMAIL")
        expect(described_class.contact_for(creator.id)).to eq(primary.email)
        incident = MediaSafetyCase.create!(user_id: primary.id, media_asset_id: 7, upload_key: "media/uploads/abc",
          signal: "manual", provider_reference: "test")
        expect(ReportMailer.with(case_id: incident.id).media_alert.to).to eq([ escalation ])
        ENV.delete("CHILD_SAFETY_ESCALATION_EMAIL")
        expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
        expect(described_class.contact_for(creator.id)).to eq(primary.email)
        expect { ReportMailer.with(case_id: incident.id).media_alert.to }.to raise_error(ChildSafety::Unavailable)
      end

      it "identifies the intentional exclusion in preflight without exposing either address" do
        stub_const("ARGV", [ primary.profile.handle ])
        allow(MediaModeration).to receive(:current).and_return(MediaModeration::Rekognition.new)
        recovery = double(enabled?: true, klass: "MediaSafetyRecoveryJob", cron: "*/2 * * * *")
        allow(Sidekiq::Cron::Job).to receive(:find).with("media_safety_recovery").and_return(recovery)
        preflight = Rails.root.join("deploy/creator-media/check_safety.rb")
        expect { load preflight }.to output(satisfy do |text|
          text.include?("except the sole reviewer (ID #{primary.id})") && text.include?("Selected creator intake: disabled") &&
            text.include?("reviewer, text posts only") && !text.include?(primary.email) && !text.include?(escalation)
        end).to_stdout
        ENV.delete("CHILD_SAFETY_ESCALATION_EMAIL")
        expect { load preflight }.to output(satisfy do |text|
          text.include?("WARNING: No safe independent contact") && text.include?("Global photo intake: enabled") &&
            text.include?("Selected creator intake: disabled") && !text.include?(primary.email)
        end).to_stdout
        held = ready_photo(creator, status: "held")
        held.update!(moderation: held.moderation.merge("launch_reviewer_id" => backup.id))
        expect { load preflight }.to raise_error(SystemExit, /pending launch photos/)
          .and output(/waiting for review/).to_stdout.and output(/NOT READY/).to_stderr
      end
    end

    context "with a founder pilot" do
      let(:incident) do
        MediaSafetyCase.create!(user_id: primary.id, media_asset_id: 7, upload_key: "media/uploads/abc",
          signal: "manual", provider_reference: "test")
      end

      before do
        make_poster(primary).enable_feature!(:photo_uploads)
        primary.profile.enable_feature!(:photo_auto_approval)
        primary.verify_email!
        backup.verify_email!
        ENV.update("CHILD_SAFETY_PROVIDER" => "founder", "MEDIA_REGION" => "us-east-1",
                   "CHILD_SAFETY_FOUNDER_ID" => primary.id.to_s)
        ENV.delete("CHILD_SAFETY_EMAIL")
      end

      it "still requires both checks and the vault for the original founder mode" do
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(true)
        expect(MediaStorage.photo_uploads_enabled?).to be(false)
        %w[CHILD_SAFETY_ADMIN_IDS CHILD_SAFETY_FOUNDER_ID HIVE_CSA_PROJECT_ID HIVE_CSA_API_KEY
           MEDIA_REGION CHILD_SAFETY_BUCKET CHILD_SAFETY_KMS_KEY_ARN CHILD_SAFETY_RUNBOOK_APPROVED
           MEDIA_UPLOADS_ENABLED].each do |key|
          value = ENV.delete(key)
          expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false), "missing #{key}"
          ENV[key] = value
        end
        ENV["MEDIA_MODERATION"] = "off"
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
        ENV.update("MEDIA_MODERATION" => "rekognition", "CHILD_SAFETY_EMAIL" => primary.email,
                   "CHILD_SAFETY_ADMIN_IDS" => primary.id.to_s)
        %w[manual_review hybrid hive_combined].each do |mode|
          ENV["CHILD_SAFETY_PROVIDER"] = mode
          expect(described_class.blockers).to contain_exactly("CHILD_SAFETY_ADMIN_IDS")
        end
      end

      it "skips Hive only by explicit choice and keeps the founder gate, alerts and safety requirements" do
        ENV["CHILD_SAFETY_PROVIDER"] = "founder_rekognition"
        expect(ChildSafety::HiveCombined).not_to receive(:new)
        expect(described_class.check("unused")).to eq(:not_run)
        ENV.delete("HIVE_CSA_API_KEY")
        ENV.delete("HIVE_CSA_PROJECT_ID")
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(true)
        expect(MediaStorage.photo_uploads_enabled?).to be(false)
        expect(ReportMailer.with(case_id: incident.id).media_alert.to).to eq([ backup.email ])
        %w[CHILD_SAFETY_ADMIN_IDS CHILD_SAFETY_FOUNDER_ID MEDIA_REGION MEDIA_BUCKET
           CHILD_SAFETY_BUCKET CHILD_SAFETY_KMS_KEY_ARN CHILD_SAFETY_RUNBOOK_APPROVED
           MEDIA_UPLOADS_ENABLED].each do |key|
          value = ENV.delete(key)
          expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false), "missing #{key}"
          ENV[key] = value
        end
        ENV["MEDIA_MODERATION"] = "off"
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
        ENV["MEDIA_MODERATION"] = "rekognition"
        primary.update!(role: "member")
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
      end

      it "rejects ambiguous or unlisted founder IDs and rechecks admin status even with a configured pager" do
        ENV["CHILD_SAFETY_EMAIL"] = "pager@example.org"
        [ "", "0", "#{primary.id}x", "#{primary.id},#{backup.id}", create(:user).id.to_s ].each do |value|
          ENV["CHILD_SAFETY_FOUNDER_ID"] = value
          expect(described_class.blockers).to include("CHILD_SAFETY_FOUNDER_ID")
          expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
        end
        ENV["CHILD_SAFETY_FOUNDER_ID"] = primary.id.to_s
        primary.update!(role: "member")
        expect(described_class.blockers).to include("CHILD_SAFETY_ADMIN_IDS")
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
      end

      it "routes founder reports and incidents exclusively to another confirmed responder" do
        expect(ReportMailer.with(case_id: incident.id).media_alert.to).to eq([ backup.email ])
        report = Report.create!(subject: primary.profile, reason: "child_safety", details: "Private text")
        mail = ActionMailer::Base.deliveries.last
        expect(mail.to).to eq([ backup.email ])
        expect(mail.reply_to).to eq([ backup.email ])
        expect(mail.body.to_s).not_to include("Private text")

        ENV["CHILD_SAFETY_EMAIL"] = primary.email
        expect(ReportMailer.with(report_id: report.id).urgent.to).to eq([ backup.email ])
        backup.update!(email: "unconfirmed@example.org")
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
        expect { ReportMailer.with(report_id: report.id).urgent.message }.to raise_error(ChildSafety::Unavailable)
        expect { ReportMailer.with(case_id: incident.id).media_alert.message }.to raise_error(ChildSafety::Unavailable)
      end

      it "never falls back to the founder for their own alerts when no independent contact exists" do
        ENV["CHILD_SAFETY_ADMIN_IDS"] = primary.id.to_s
        expect(MediaStorage.photo_uploads_enabled?(primary)).to be(false)
        expect { ReportMailer.with(case_id: incident.id).media_alert.message }.to raise_error(ChildSafety::Unavailable)
        expect { described_class.contact_for(primary.id) }.to raise_error(ChildSafety::Unavailable)
        primary.update!(email: "changed@example.org")
        expect(described_class.blockers).to include("CHILD_SAFETY_EMAIL")
      end

      it "bypasses a shared pager for either admin but uses it for unrelated creators" do
        ENV["CHILD_SAFETY_EMAIL"] = "pager@example.org"
        expect(described_class.contact_for(primary.id)).to eq(backup.email)
        expect(described_class.contact_for(backup.id)).to eq(primary.email)
        expect(described_class.contact_for(create(:user).id)).to eq("pager@example.org")
      end

      it "checks the designated account with intake off and does not print the address" do
        ENV["MEDIA_UPLOADS_ENABLED"] = "false"
        stub_const("ARGV", [])
        allow(MediaModeration).to receive(:current).and_return(MediaModeration::Rekognition.new)
        recovery = double(enabled?: true, klass: "MediaSafetyRecoveryJob", cron: "*/2 * * * *")
        allow(Sidekiq::Cron::Job).to receive(:find).with("media_safety_recovery").and_return(recovery)
        preflight = Rails.root.join("deploy/creator-media/check_safety.rb")
        expect { load preflight }.to output(satisfy { |text|
          text.include?("Independent reviewers: 1") && text.include?("Selected creator intake: disabled") &&
            text.include?("auto-approve after both checks pass") && !text.include?(primary.email)
        }).to_stdout

        ENV["CHILD_SAFETY_PROVIDER"] = "founder_rekognition"
        ENV.delete("HIVE_CSA_API_KEY")
        ENV.delete("HIVE_CSA_PROJECT_ID")
        expect { load preflight }.to output(/auto-approve after Rekognition passes \(no Hive matching\)/).to_stdout

        ARGV << backup.profile.handle
        expect { load preflight }.to raise_error(SystemExit, /eligible pilot creator/)
          .and output(/Selected creator intake: disabled/).to_stdout
          .and output(/NOT READY/).to_stderr
      end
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
