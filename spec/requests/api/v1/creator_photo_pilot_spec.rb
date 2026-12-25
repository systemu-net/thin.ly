require "rails_helper"

RSpec.describe "Creator photo pilot", type: :request do
  include AuthHelpers

  let(:profile) { make_poster }
  let(:creator) { profile.user }
  let(:reviewer) { create(:user, role: "admin") }
  let(:backup) { create(:user, role: "admin") }
  let(:dir) { Pathname(Dir.mktmpdir("pilot")) }
  let(:storage) { MediaStorage::Local.new(dir.join("store")) }
  let(:client) { Aws::Rekognition::Client.new(region: "us-east-1", stub_responses: true) }
  let(:bytes) { File.binread(PhotoFixtures.make(dir.join("test.jpg"), "-size", "320x200", "xc:gray")) }
  let(:queue) { "/api/v1/admin/held_photos" }
  let(:mode) { "manual_review" }

  before do
    profile.enable_feature!(:photo_uploads) unless %w[creators_rekognition creator_launch].include?(mode)
    stub_const("ENV", ENV.to_h.except("HIVE_CSA_PROJECT_ID", "HIVE_CSA_API_KEY").merge(
      "MEDIA_BUCKET" => "creator-store", "MEDIA_UPLOADS_ENABLED" => "true", "MEDIA_REGION" => "us-east-1",
      "MEDIA_MODERATION" => "rekognition", "CHILD_SAFETY_PROVIDER" => mode,
      "CHILD_SAFETY_EMAIL" => "safety@example.org", "CHILD_SAFETY_ADMIN_IDS" => "#{reviewer.id},#{backup.id}",
      "CHILD_SAFETY_BUCKET" => "separate-vault", "CHILD_SAFETY_RUNBOOK_APPROVED" => "true",
      "CHILD_SAFETY_KMS_KEY_ARN" => "arn:aws:kms:us-east-1:123456789012:key/test-key"
    ))
    allow(Rails.env).to receive(:production?).and_return(true)
    allow(MediaStorage).to receive(:backend).and_return(storage)
    allow(MediaModeration).to receive(:current).and_return(MediaModeration::Rekognition.new(client: client))
    client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [] })
    expect(ChildSafety::HiveCombined).not_to receive(:new) if %w[manual_review founder_rekognition creators_rekognition creator_launch].include?(mode)
  end

  after { FileUtils.rm_rf(dir) }

  def start(user = creator, size: 100)
    post "/api/v1/media", params: { content_type: "image/jpeg", byte_size: size }, headers: auth_headers(user), as: :json
  end

  def preview(photo, as: reviewer)
    get "#{queue}/#{photo.id}", headers: auth_headers(as)
    response.parsed_body["photo"]
  end

  def decide(photo, decision, as: reviewer, token: nil)
    patch "#{queue}/#{photo.id}", params: { decision: decision, review_token: token }, headers: auth_headers(as), as: :json
  end

  def staged_photo
    start(size: bytes.bytesize)
    photo = MediaAsset.find(response.parsed_body.dig("media", "id"))
    storage.write(photo.upload_key, bytes)
    photo
  end

  def upload(status: "held")
    photo = staged_photo
    post "/api/v1/media/#{photo.id}/complete", headers: auth_headers(creator)
    expect(response).to have_http_status(:accepted)
    expect(photo.reload.status).to eq(status)
    photo
  end

  it "blocks new uploads and imports and fails queued media privately at the shared limit" do
    allow(RekognitionUsage).to receive(:attempt_limit).and_return(1)
    queued = staged_photo
    queued.update!(status: "uploaded")
    held = upload
    expect { start }.not_to change(MediaAsset, :count)
    expect(response).to have_http_status(:service_unavailable)
    expect(MediaImport).not_to receive(:addresses_for)
    expect { MediaImport.call(user: creator, url: "https://example.org/test.jpg") }.to raise_error(MediaImport::Error, /paused/)
    2.times { MediaProcessJob.perform_now(queued.id) }
    expect(queued.reload.status).to eq("failed")
    expect(queued.variants).to be_empty
    expect(held.processing_allowed?).to be(true)
    expect(client.api_requests.size).to eq(1)
  end

  it "reports per-account eligibility, blocks unauthorized uploads and imports, and leaves text posts alone" do
    other = make_poster(create(:user), handle: "othercreator").user
    [ creator, other ].each do |user|
      get "/api/v1/current_user", headers: auth_headers(user)
      expect(response.parsed_body.dig("user", "photo_uploads_enabled")).to eq(user == creator)
      get "/api/v1/profiles/#{user.profile.handle}", headers: auth_headers(user)
      expect(response.parsed_body["photo_uploads_enabled"]).to eq(user == creator)
    end
    expect { start(other) }.not_to change(MediaAsset, :count)
    expect(response).to have_http_status(:service_unavailable)
    expect(MediaImport).not_to receive(:addresses_for)
    expect { MediaImport.call(user: other, url: "https://example.org/test.jpg") }.to raise_error(MediaImport::Error)
    post "/api/v1/posts", params: { caption: "Hello", status: "published" }, headers: auth_headers(other), as: :json
    expect(other.profile.posts.sole).to be_published
  end

  it "rechecks completion, cover selection, draft attachments and queued work after revocation" do
    start
    photo = creator.media_assets.sole
    expect(photo).to be_manual_review
    profile.disable_feature!(:photo_uploads)
    post "/api/v1/media/#{photo.id}/complete", headers: auth_headers(creator)
    expect(response).to have_http_status(:service_unavailable)
    photo.update!(status: "uploaded")
    expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
    expect(photo.reload.status).to eq("uploaded")
    post "/api/v1/posts", params: { photo_ids: [ photo.id ], status: "draft" }, headers: auth_headers(creator), as: :json
    expect(response).to have_http_status(:unprocessable_content)
    put "/api/v1/profile/cover", params: { media_id: photo.id }, headers: auth_headers(creator), as: :json
    expect(response).to have_http_status(:service_unavailable)
    ENV.update("CHILD_SAFETY_PROVIDER" => "hive_combined", "HIVE_CSA_API_KEY" => "dummy", "HIVE_CSA_PROJECT_ID" => "test")
    expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
  end

  shared_examples "automatic photo approval" do |matching_result|
    before { profile.enable_feature!(:photo_auto_approval) unless %w[creators_rekognition creator_launch].include?(mode) }

    it "releases clean photos for posts and covers after the configured checks without a review" do
      photo = upload(status: "ready")
      expect(photo.moderation).to include("auto_approved" => true, "child_safety_decision" => matching_result,
                                         "rekognition_decision" => "ok", "review_mode" => mode)
      expect(storage.head(photo.upload_key)).to be_nil
      post "/api/v1/posts", params: { photo_ids: [ photo.id ], status: "published" }, headers: auth_headers(creator), as: :json
      expect(profile.posts.sole).to be_published
      cover = upload(status: "ready")
      put "/api/v1/profile/cover", params: { media_id: cover.id }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body).to include("cover_photo_status" => "ready")
      get "/api/v1/profiles/#{profile.handle}"
      expect(response.parsed_body.dig("cover_photo", "src")).to include("/public/")
      expect(checker).to have_received(:check).twice if matching_result == "clear"
      expect(client.api_requests.pluck(:operation_name)).to eq([ :detect_moderation_labels ] * 2)
      expect(MediaAsset.reviewable_by(reviewer)).to be_empty
    end
  end

  shared_examples "a screened pilot" do
    let(:checker) { instance_double(ChildSafety::HiveCombined, check: :clear) }

    before do
      ENV.update("HIVE_CSA_PROJECT_ID" => "test-project", "HIVE_CSA_API_KEY" => "dummy")
      allow(ChildSafety::HiveCombined).to receive(:new).and_return(checker)
    end

    include_examples "automatic photo approval", "clear"

    it "rejects a skipped match check instead of falling back to Rekognition alone" do
      photo = staged_photo
      photo.update!(status: "uploaded")
      allow(checker).to receive(:check).and_return(:not_run)
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
      expect(photo.reload.variants).to be_empty
      expect(client.api_requests).to be_empty
    end

    it "retries original cleanup after automatic approval without rechecking or deleting the published variants" do
      allow(storage).to receive(:delete).and_raise(IOError)
      photo = upload(status: "ready")
      expect(MediaFileCleanup.sole.media_asset_id).to eq(photo.id)
      expect(storage.head(photo.upload_key)).to be_present
      allow(storage).to receive(:delete).and_call_original
      MediaSafetyRecoveryJob.new.perform
      expect(storage.head(photo.upload_key)).to be_nil
      expect(storage.head(photo.variants.dig("grid", "key"))).to be_present
      expect(checker).to have_received(:check).once
    end

    it "retries without releasing files on provider errors, incomplete scans or a different worker mode" do
      photo = staged_photo
      photo.update!(status: "uploaded")
      ENV["CHILD_SAFETY_PROVIDER"] = "hive_combined"
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
      ENV["CHILD_SAFETY_PROVIDER"] = mode
      allow(checker).to receive(:check).and_raise(ChildSafety::Unavailable)
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
      allow(checker).to receive(:check).and_return(:clear)
      client.stub_responses(:detect_moderation_labels, { moderation_labels: [] })
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
      expect(photo.reload).to have_attributes(status: "processing", variants: {})
      expect(MediaAsset.reviewable_by(reviewer)).to be_empty
      expect(storage.head(photo.upload_key)).to be_present
      client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [] })
      MediaProcessJob.new.perform(photo.id)
      expect(photo.reload).to be_ready
    end

    it "routes a restricted signal directly to preservation without creating a review preview" do
      allow(checker).to receive(:check).and_return(ChildSafety::Signal.new(:match, "test-task"))
      vault = instance_double(ChildSafety::Vault)
      allow(ChildSafety::Vault).to receive(:new).and_return(vault)
      expect(vault).to receive(:preserve!)
      photo = upload(status: "failed")
      expect(client.api_requests).to be_empty
      expect(photo.variants).to be_empty
      expect(MediaSafetyCase.sole.media_asset_id).to eq(photo.id)
      expect(MediaAsset.reviewable_by(reviewer)).to be_empty
    end
  end

  describe "hybrid moderation", if: PhotoFixtures.imagemagick? do
    let(:mode) { "hybrid" }
    include_examples "a screened pilot"

    it "keeps a flagged cover private until a named responder reviews it" do
      allow(checker).to receive(:check).and_return(:hold)
      photo = upload
      put "/api/v1/profile/cover", params: { media_id: photo.id }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body).to include("cover_photo_status" => "held", "cover_photo" => nil)
      expect(photo.variants.values.pluck("key")).to all(start_with("media/private/"))
      expect(storage.head(photo.upload_key)).to be_present
      expect(MediaAsset.reviewable_by(create(:user, role: "admin"))).to be_empty
      get queue, headers: auth_headers(reviewer)
      expect(response.parsed_body["photos"].sole).to include("manual_review" => true, "flagged" => true, "preview" => nil)
      decide(photo, "allow")
      expect(response).to have_http_status(:conflict)
      decide(photo, "allow", token: preview(photo).fetch("review_token"))
      expect(profile.reload.cover_photo_json[:src]).to include("/public/")
      expect(storage.head(photo.upload_key)).to be_nil
    end

    it "blocks the whole post for one Rekognition flag and keeps the members-only audience" do
      profile.enable_feature!(:members)
      clean = upload(status: "ready")
      client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] })
      flagged = upload
      expect(MediaAsset.reviewable_by(reviewer)).to contain_exactly(flagged)
      expect(flagged.moderation).to include("auto_approved" => false, "rekognition_decision" => "hold")
      post "/api/v1/posts", params: { photo_ids: [ clean.id, flagged.id ], status: "draft", audience: "members" },
           headers: auth_headers(creator), as: :json
      draft = profile.posts.sole
      expect { draft.publish! }.to raise_error(ActiveRecord::RecordInvalid, /review/)
      decide(flagged, "allow", token: preview(flagged).fetch("review_token"))
      draft.reload.publish!
      expect(draft.photos.map { |p| p.url("grid") }).to all(include("/private/", "?sig="))
    end

    it "does not retroactively grant trust or release a photo after revocation mid-scan" do
      profile.disable_feature!(:photo_auto_approval)
      allow(checker).to receive(:check) { profile.enable_feature!(:photo_auto_approval); :clear }
      expect(upload.moderation).to include("auto_eligible" => false, "auto_approved" => false)
      allow(checker).to receive(:check) { profile.disable_feature!(:photo_auto_approval); :clear }
      expect(upload.moderation).to include("auto_eligible" => true, "auto_approved" => false)
      expect(MediaAsset.reviewable_by(reviewer).count).to eq(2)
    end
  end

  shared_examples "founder restrictions" do
    before do
      creator.update!(role: "admin")
      creator.verify_email!
      reviewer.verify_email!
      backup.verify_email!
      ENV.update("CHILD_SAFETY_FOUNDER_ID" => creator.id.to_s, "CHILD_SAFETY_ADMIN_IDS" => "#{creator.id},#{backup.id}")
      ENV.delete("CHILD_SAFETY_EMAIL")
    end

    it "keeps even another trusted responder out of post and cover intake" do
      other = make_poster(reviewer, handle: "anothercreator")
      other.enable_feature!(:photo_uploads)
      other.enable_feature!(:photo_auto_approval)
      ENV["CHILD_SAFETY_ADMIN_IDS"] = "#{reviewer.id},#{creator.id}"
      expect(MediaStorage.photo_uploads_enabled?(creator)).to be(true)
      expect { start(reviewer) }.not_to change(MediaAsset, :count)
      expect(response).to have_http_status(:service_unavailable)
      expect { MediaImport.call(user: reviewer, url: "https://example.org/test.jpg") }.to raise_error(MediaImport::Error)
      put "/api/v1/profile/cover", params: { media_id: 123 }, headers: auth_headers(reviewer), as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(client.api_requests).to be_empty
    end

    it "keeps flagged covers private until a different named admin opens and approves them" do
      client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] })
      photo = upload
      put "/api/v1/profile/cover", params: { media_id: photo.id }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body).to include("cover_photo_status" => "held", "cover_photo" => nil)
      expect(photo.variants.values.pluck("key")).to all(start_with("media/private/"))
      [ creator, reviewer ].each do |admin|
        get queue, headers: auth_headers(admin)
        expect(response.parsed_body["held"]).to eq(0)
        preview(photo, as: admin)
        expect(response).to have_http_status(:not_found)
        decide(photo, "allow", as: admin)
        expect(response).to have_http_status(:not_found)
      end
      ENV["CHILD_SAFETY_ADMIN_IDS"] += ",#{reviewer.id}"
      token = preview(photo).fetch("review_token")
      decide(photo, "allow", as: creator, token: token)
      expect(response).to have_http_status(:not_found)
      expect(photo.reload).to be_held
      decide(photo, "allow", token: token)
      expect(photo.reload.moderation["reviewed_by"]).to eq(reviewer.id)
      expect(profile.reload.cover_photo_json[:src]).to include("/public/")
    end

    it "does not publish a flagged post or release a hold on job retry" do
      client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] })
      photo = upload
      expect(photo.moderation).to include("auto_approved" => false, "rekognition_decision" => "hold")
      post "/api/v1/posts", params: { photo_ids: [ photo.id ], status: "draft" }, headers: auth_headers(creator), as: :json
      expect { profile.posts.sole.publish! }.to raise_error(ActiveRecord::RecordInvalid, /review/)
      MediaProcessJob.new.perform(photo.id)
      expect(photo.reload).to be_held
      expect(client.api_requests.size).to eq(1)
    end
  end

  describe "founder pilot", if: PhotoFixtures.imagemagick? do
    let(:mode) { "founder" }
    include_examples "a screened pilot"
    include_examples "founder restrictions"

    it "rechecks trust at release and never reassigns a queued upload to a different founder" do
      allow(checker).to receive(:check) { profile.disable_feature!(:photo_auto_approval); :clear }
      expect(upload.moderation).to include("auto_eligible" => true, "auto_approved" => false)
      profile.enable_feature!(:photo_auto_approval)
      queued = staged_photo
      queued.update!(status: "uploaded")
      ENV["CHILD_SAFETY_ADMIN_IDS"] += ",#{reviewer.id}"
      ENV["CHILD_SAFETY_FOUNDER_ID"] = reviewer.id.to_s
      reviewer.verify_email!
      expect { MediaProcessJob.new.perform(queued.id) }.to raise_error(ChildSafety::Unavailable)
      expect(queued.reload.status).to eq("uploaded")
    end
  end

  describe "Rekognition-only founder pilot", if: PhotoFixtures.imagemagick? do
    let(:mode) { "founder_rekognition" }
    include_examples "automatic photo approval", "not_run"
    include_examples "founder restrictions"

    it "keeps failed and incomplete scans private and refuses to process across modes" do
      photo = staged_photo
      photo.update!(status: "uploaded")
      client.stub_responses(:detect_moderation_labels, "AccessDeniedException", { moderation_labels: [] })
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(Aws::Rekognition::Errors::AccessDeniedException)
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
      ENV.update("CHILD_SAFETY_PROVIDER" => "founder", "HIVE_CSA_PROJECT_ID" => "test", "HIVE_CSA_API_KEY" => "dummy")
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
      expect(photo.reload).to have_attributes(status: "processing", variants: {})
      expect(storage.head(photo.upload_key)).to be_present
      expect(MediaAsset.reviewable_by(reviewer)).to be_empty
    end

    it "requires the individual auto-approval grant at admission and release" do
      profile.disable_feature!(:photo_auto_approval)
      allow(client).to receive(:detect_moderation_labels).and_wrap_original do |original, **params|
        profile.enable_feature!(:photo_auto_approval)
        original.call(**params)
      end
      expect(upload.moderation).to include("auto_eligible" => false, "auto_approved" => false)
      allow(client).to receive(:detect_moderation_labels).and_wrap_original do |original, **params|
        profile.disable_feature!(:photo_auto_approval)
        original.call(**params)
      end
      expect(upload.moderation).to include("auto_eligible" => true, "auto_approved" => false)
    end
  end

  shared_examples "creator access without grants" do
    it "allows ordinary creators without grants or email verification, but never a fan or anonymous viewer" do
      [ creator, create(:user) ].each do |user|
        expect(user).not_to be_email_verified
        expect(user.profile.feature?(:photo_uploads)).to be(false)
        expect(user.profile.feature?(:photo_auto_approval)).to be(false)
        get "/api/v1/current_user", headers: auth_headers(user)
        expect(response.parsed_body.dig("user", "photo_uploads_enabled")).to be(true)
        expect { start(user) }.to change(user.media_assets, :count).by(1)
        expect(user.media_assets.sole.moderation).to include("review_mode" => mode, "auto_eligible" => true)
      end
      expect(MediaStorage.photo_uploads_enabled?(nil)).to be(false)
      expect { start(create(:user, onboarding: "fan")) }.not_to change(MediaAsset, :count)
      ENV["CREATOR_FEATURES"] = ""
      expect { start(create(:user)) }.not_to change(MediaAsset, :count)
    end
  end

  describe "Creator Launch Mode" do
    let(:mode) { "creator_launch" }

    before do
      reviewer.verify_email!
      ENV.delete("CHILD_SAFETY_ESCALATION_EMAIL")
      ENV.update("CHILD_SAFETY_ADMIN_IDS" => reviewer.id.to_s, "CHILD_SAFETY_FOUNDER_ID" => reviewer.id.to_s,
                 "CREATOR_FEATURES" => "posts,members")
    end

    include_examples "creator access without grants"

    describe "video moderation" do
      let(:clip_bytes) { "local MP4 fixture" }
      let(:staged_clip) do
        post "/api/v1/media", params: { content_type: "video/mp4", byte_size: clip_bytes.bytesize }, headers: auth_headers(creator), as: :json
        expect(response.status).to eq(201)
        asset = MediaAsset.find(response.parsed_body.dig("media", "id"))
        storage.write(asset.upload_key, clip_bytes)
        asset
      end
      let(:clip) do
        post "/api/v1/media/#{staged_clip.id}/complete", headers: auth_headers(creator)
        expect(response.status).to eq(202)
        staged_clip.reload
      end

      before do
        skip "ImageMagick unavailable" unless PhotoFixtures.imagemagick?
        ENV["MEDIA_VIDEO_UPLOADS_ENABLED"] = "true"
        poster = PhotoFixtures.make(dir.join("sample.png"), "-size", "320x200", "xc:gray")
        allow(VideoTranscoder).to receive(:new) do |source, _dir|
          playback = { "path" => source, "width" => 320, "height" => 200, "duration_ms" => 4000 }
          instance_double(VideoTranscoder, call: [ playback, [ poster, poster ] ])
        end
      end

      it "allows publishing after every sample passes, keeping playback private until publication" do
        expect(MediaStorage.video_uploads_enabled?(reviewer)).to be(false)
        expect(clip).to be_ready
        expect(client.api_requests.pluck(:operation_name)).to eq([ :detect_moderation_labels ] * 2)
        expect(clip.moderation).to include("sampled_frames" => 2, "rekognition_decision" => "ok", "auto_approved" => true)
        expect(clip.url("playback")).to include("/private/", "?sig=")
        expect(storage.head(clip.upload_key)).to be_nil
        expect(MediaAsset.reviewable_by(reviewer)).to be_empty
        expect(profile.posts).to be_empty

        post "/api/v1/posts", params: { photo_ids: [ clip.id ], status: "published" }, headers: auth_headers(creator), as: :json
        expect(response.status).to eq(201)
        expect(profile.posts.sole).to be_published
        expect(clip.reload.url("playback")).to include("/public/")
      end

      it "still requires video review outside Creator Launch even when photos are automatically approved" do
        backup.verify_email!
        ENV.update("CHILD_SAFETY_PROVIDER" => "creators_rekognition", "CHILD_SAFETY_ADMIN_IDS" => "#{reviewer.id},#{backup.id}")
        expect(clip).to be_held
        expect(clip.moderation).to include("auto_eligible" => true, "rekognition_decision" => "ok", "auto_approved" => false)
      end

      it "keeps the video private when a later sample fails or returns an incomplete result" do
        staged_clip.update!(status: "uploaded")
        clear = { moderation_model_version: "7.0", moderation_labels: [] }
        client.stub_responses(:detect_moderation_labels, clear, "AccessDeniedException", clear, { moderation_labels: [] })
        expect { MediaProcessJob.new.perform(staged_clip.id) }.to raise_error(Aws::Rekognition::Errors::AccessDeniedException)
        expect { MediaProcessJob.new.perform(staged_clip.id) }.to raise_error(ChildSafety::Unavailable)
        expect(staged_clip.reload).to have_attributes(status: "processing", variants: {})
        expect(storage.head(staged_clip.upload_key)).to be_present
        expect(MediaAsset.reviewable_by(reviewer)).to be_empty
      end

      it "requires independent review when an earlier sample is flagged even if the last passes" do
        client.stub_responses(:detect_moderation_labels,
          { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] },
          { moderation_model_version: "7.0", moderation_labels: [] })
        expect(clip).to be_held
        expect(clip.moderation).to include("sampled_frames" => 2, "rekognition_decision" => "hold", "auto_approved" => false)
        expect(clip.api_json[:urls]).to be_empty
        expect(storage.head(clip.upload_key)).to be_present
        get queue, headers: auth_headers(reviewer)
        expect(response.parsed_body["photos"].sole).to include("kind" => "video", "flagged" => true, "preview" => nil)
        post "/api/v1/posts", params: { photo_ids: [ clip.id ], status: "published" }, headers: auth_headers(creator), as: :json
        expect(response.status).to eq(422)
        post "/api/v1/posts", params: { photo_ids: [ clip.id ], status: "draft" }, headers: auth_headers(creator), as: :json
        expect(response.status).to eq(201)
        decide(clip, "allow")
        expect(response.status).to eq(409)
        expect(preview(clip, as: backup)).to be_nil
        data = preview(clip)
        expect(data["preview"]).to include("/private/", "playback.mp4?sig=")
        decide(clip, "allow", token: data.fetch("review_token"))
        expect(clip.reload).to be_ready
        expect(clip.url("playback")).to include("/private/", "?sig=")
        expect(storage.head(clip.upload_key)).to be_nil
      end

      it "keeps later flags and preserves the original on escalation" do
        client.stub_responses(:detect_moderation_labels,
          { moderation_model_version: "7.0", moderation_labels: [] },
          { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] })
        expect(clip.moderation["rekognition_decision"]).to eq("hold")
        expect(clip.moderation["labels"].pluck("name")).to eq([ "Violence" ])
        vault = instance_double(ChildSafety::Vault)
        allow(ChildSafety::Vault).to receive(:new).and_return(vault)
        expect(vault).to receive(:preserve!) { |_, path| expect(File.binread(path)).to eq(clip_bytes) }
        decide(clip, "escalate")
        expect(MediaSafetyCase.sole.preserved_at).to be_present
        expect(clip.reload.variants).to be_empty
      end
    end

    it "keeps the reviewer text-only even with old grants, API access or a previously uploaded file" do
      make_poster(reviewer, handle: "soleadmin").enable_feature!(:photo_uploads)
      reviewer.profile.enable_feature!(:photo_auto_approval)
      get "/api/v1/current_user", headers: auth_headers(reviewer)
      expect(response.parsed_body.dig("user", "photo_uploads_enabled")).to be(false)
      get "/api/v1/profiles/#{reviewer.profile.handle}", headers: auth_headers(reviewer)
      expect(response.parsed_body["photo_uploads_enabled"]).to be(false)
      expect { start(reviewer) }.not_to change(MediaAsset, :count)
      expect(response).to have_http_status(:service_unavailable)
      key = ApiKey.generate!(user: reviewer, name: "scheduler")
      post "/api/v1/media", params: { content_type: "image/jpeg", byte_size: 100 },
           headers: { "Authorization" => "Bearer #{key.plaintext}" }, as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(MediaImport).not_to receive(:addresses_for)
      expect { MediaImport.call(user: reviewer, url: "https://example.org/test.jpg") }.to raise_error(MediaImport::Error)

      photo = ready_photo(reviewer)
      put "/api/v1/profile/cover", params: { media_id: photo.id }, headers: auth_headers(reviewer), as: :json
      expect(response).to have_http_status(:service_unavailable)
      post "/api/v1/posts", params: { photo_ids: [ photo.id ], status: "draft" }, headers: auth_headers(reviewer), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      post "/api/v1/posts", params: { caption: "Hello", status: "published" }, headers: auth_headers(reviewer), as: :json
      expect(reviewer.profile.posts.sole).to be_published
    end

    it "does not publish existing drafts or scheduled photos after the reviewer is excluded" do
      ENV["CHILD_SAFETY_PROVIDER"] = "creators_rekognition"
      page = make_poster(reviewer, handle: "soleadmin")
      old_post = publish_post(page)
      scheduled = waiting_post(page, at: 1.minute.ago)
      draft = page.posts.create!(user: reviewer, caption: "A draft")
      ready_photo(reviewer, post: draft)
      ENV["CHILD_SAFETY_PROVIDER"] = mode
      expect { draft.reload.publish! }.to raise_error(ActiveRecord::RecordInvalid, /review account/)
      PublishDuePostsJob.new.perform
      expect(scheduled.reload).to be_draft
      expect(old_post.reload).to be_published
    end

    it "blocks completion and processing of previous uploads when the uploader becomes the reviewer" do
      start
      photo = creator.media_assets.sole
      creator.update!(role: "admin")
      creator.verify_email!
      ENV.update("CHILD_SAFETY_ADMIN_IDS" => creator.id.to_s, "CHILD_SAFETY_FOUNDER_ID" => creator.id.to_s)
      post "/api/v1/media/#{photo.id}/complete", headers: auth_headers(creator)
      expect(response).to have_http_status(:service_unavailable)
      photo.update!(status: "uploaded")
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
      expect(client.api_requests).to be_empty
    end

    context "with photo processing", if: PhotoFixtures.imagemagick? do
      include_examples "automatic photo approval", "not_run"

      it "accepts other admins as creators but only the designated reviewer can open and approve a held cover" do
        creator.update!(role: "admin")
        client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] })
        photo = upload
        expect(photo.moderation).to include("launch_reviewer_id" => reviewer.id, "auto_approved" => false, "rekognition_decision" => "hold")
        expect(photo.variants.values.pluck("key")).to all(start_with("media/private/"))
        put "/api/v1/profile/cover", params: { media_id: photo.id }, headers: auth_headers(creator), as: :json
        expect(response.parsed_body).to include("cover_photo_status" => "held", "cover_photo" => nil)
        get queue, headers: auth_headers(reviewer)
        expect(response.parsed_body["photos"].sole).to include("flagged" => true, "preview" => nil)
        key = ApiKey.generate!(user: reviewer, name: "scheduler")
        get "#{queue}/#{photo.id}", headers: { "Authorization" => "Bearer #{key.plaintext}" }
        expect(response).to have_http_status(:not_found)
        token = preview(photo).fetch("review_token")
        [ creator, backup ].each do |other|
          expect(MediaAsset.reviewable_by(other)).to be_empty
          preview(photo, as: other)
          expect(response).to have_http_status(:not_found)
          decide(photo, "allow", as: other, token: token)
          expect(response).to have_http_status(:not_found)
          expect(photo.reload).to be_held
        end
        decide(photo, "allow", token: token)
        expect(photo.reload).to be_ready
        expect(profile.reload.cover_photo_json[:src]).to include("/public/")
      end

      it "does not delegate held photos after a responder or provider switch" do
        client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] })
        photo = upload
        backup.verify_email!
        ENV.update("CHILD_SAFETY_ADMIN_IDS" => backup.id.to_s, "CHILD_SAFETY_FOUNDER_ID" => backup.id.to_s)
        expect(MediaAsset.reviewable_by(backup)).to be_empty
        expect(MediaAsset.reviewable_by(reviewer)).to be_empty
        ENV.update("CHILD_SAFETY_ADMIN_IDS" => "#{reviewer.id},#{backup.id}", "CHILD_SAFETY_PROVIDER" => "creators_rekognition")
        expect(photo.review!("remove", reviewer: backup)).to be(false)
        expect(photo.reload).to be_held
      end
    end
  end

  describe "Rekognition for all creators" do
    let(:mode) { "creators_rekognition" }

    before do
      reviewer.verify_email!
      backup.verify_email!
      ENV["CREATOR_FEATURES"] = "posts,members"
    end

    include_examples "creator access without grants"

    it "keeps text publishing open while missing an independent responder" do
      ENV["CHILD_SAFETY_ADMIN_IDS"] = reviewer.id.to_s
      expect { start }.not_to change(MediaAsset, :count)
      expect(response).to have_http_status(:service_unavailable)
      post "/api/v1/posts", params: { caption: "Hello", status: "published" }, headers: auth_headers(creator), as: :json
      expect(profile.posts.sole).to be_published
    end

    context "with photo processing", if: PhotoFixtures.imagemagick? do
      include_examples "automatic photo approval", "not_run"

      it "holds flags privately for a different responder even when the uploader is an admin" do
        creator.update!(role: "admin")
        ENV["CHILD_SAFETY_ADMIN_IDS"] += ",#{creator.id}"
        client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 95.0 } ] })
        photo = upload
        expect(photo.variants.values.pluck("key")).to all(start_with("media/private/"))
        expect(photo.api_json).to include(urls: {}, placeholder: nil)
        expect(photo.moderation).to include("auto_approved" => false, "rekognition_decision" => "hold")
        expect(MediaAsset.reviewable_by(creator)).to be_empty
        token = preview(photo).fetch("review_token")
        decide(photo, "allow", as: creator, token: token)
        expect(response).to have_http_status(:not_found)
        expect(photo.reload).to be_held
        decide(photo, "allow", token: token)
        expect(photo.reload).to be_ready
      end

      it "never releases a partial result or a queued photo after a change of policy" do
        photo = staged_photo
        photo.update!(status: "uploaded")
        client.stub_responses(:detect_moderation_labels, { moderation_labels: [] })
        expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
        ENV["CHILD_SAFETY_PROVIDER"] = "manual_review"
        profile.enable_feature!(:photo_uploads)
        expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
        expect(client.api_requests.size).to eq(1)
        expect(photo.reload).to have_attributes(status: "processing", variants: {})
      end

      it "rechecks creator eligibility after the scan" do
        photo = staged_photo
        photo.update!(status: "uploaded")
        allow(client).to receive(:detect_moderation_labels).and_wrap_original do |original, **params|
          creator.update!(onboarding: "fan")
          original.call(**params)
        end
        expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(ChildSafety::Unavailable)
        expect(photo.reload.variants).to be_empty
      end
    end
  end

  describe "review", if: PhotoFixtures.imagemagick? do
    it "keeps even clean photos private until a responder allows them, then releases the cover" do
      profile.enable_feature!(:photo_auto_approval)
      photo = upload
      expect(client.api_requests.pluck(:operation_name)).to eq([ :detect_moderation_labels ])
      expect(photo.moderation).to include("decision" => "hold", "rekognition_decision" => "ok")
      expect(photo.variants.values.pluck("key")).to all(start_with("media/private/"))
      expect(photo.api_json).to include(urls: {}, placeholder: nil, srcset: nil)
      expect(storage.head(photo.upload_key)).to be_present
      put "/api/v1/profile/cover", params: { media_id: photo.id }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body).to include("cover_photo" => nil, "cover_photo_status" => "held")
      get queue, headers: auth_headers(reviewer)
      expect(response.parsed_body["photos"].sole).to include("manual_review" => true, "flagged" => false, "preview" => nil)
      decide(photo, "allow")
      expect(response).to have_http_status(:conflict)
      opened = preview(photo)
      expect(opened["preview"]).to include("/private/", "/master.webp?sig=")
      expect(response.headers["Cache-Control"]).to include("no-store")
      decide(photo, "allow", as: backup, token: opened.fetch("review_token"))
      expect(response).to have_http_status(:conflict)
      decide(photo, "allow", token: opened.fetch("review_token"))
      expect(photo.reload).to be_ready
      expect(profile.reload.cover_photo_json[:src]).to include("/public/")
      expect(storage.head(photo.upload_key)).to be_nil
      expect(photo.moderation["reviewed_by"]).to eq(reviewer.id)
      decide(photo, "remove")
      expect(response).to have_http_status(:not_found)
    end

    it "lets creators draft but not publish or schedule until approval, preserving member-only storage" do
      profile.enable_feature!(:members)
      photo = upload
      post "/api/v1/posts", params: { photo_ids: [ photo.id ], status: "draft", audience: "members" },
           headers: auth_headers(creator), as: :json
      draft = profile.posts.sole
      expect { draft.publish! }.to raise_error(ActiveRecord::RecordInvalid, /review/)
      expect { draft.reload.schedule!(1.day.from_now) }.to raise_error(ActiveRecord::RecordInvalid, /review/)
      decide(photo, "allow", token: preview(photo).fetch("review_token"))
      expect(photo.reload).to be_private
      expect(photo.url("grid")).to include("/private/", "?sig=")
      draft.reload.publish!
      expect(draft).to be_published
    end

    it "does not expose pilot reviews to other admins or to the uploader" do
      photo = upload
      creator.update!(role: "admin")
      ENV["CHILD_SAFETY_ADMIN_IDS"] += ",#{creator.id}"
      [ creator, create(:user, role: "admin") ].each do |unauthorized|
        get queue, headers: auth_headers(unauthorized)
        expect(response.parsed_body).to eq("photos" => [], "held" => 0)
        preview(photo, as: unauthorized)
        expect(response).to have_http_status(:not_found)
        decide(photo, "allow", as: unauthorized)
        expect(response).to have_http_status(:not_found)
      end
      expect(photo.reload).to be_held
    end

    it "records flags and supports rejection, but never approval after revocation or a pause" do
      client.stub_responses(:detect_moderation_labels, { moderation_model_version: "7.0", moderation_labels: [ { name: "Violence", confidence: 96.0 } ] })
      photo = upload
      expect(photo.moderation["rekognition_decision"]).to eq("hold")
      keys = photo.variants.values.pluck("key") + [ photo.upload_key ]
      token = preview(photo).fetch("review_token")
      profile.disable_feature!(:photo_uploads)
      decide(photo, "allow", token: token)
      expect(response).to have_http_status(:conflict)
      profile.enable_feature!(:photo_uploads)
      ENV["MEDIA_UPLOADS_ENABLED"] = "false"
      decide(photo, "allow", token: token)
      expect(response).to have_http_status(:conflict)
      decide(photo, "remove")
      expect(photo.reload.status).to eq("failed")
      expect(keys.map { |key| storage.head(key) }).to all(be_nil)
    end

    it "requires a fresh review and keeps pending files out of the abandoned upload sweep" do
      photo = upload
      token = preview(photo).fetch("review_token")
      travel_to(3.days.from_now) do
        MediaCleanupJob.new.perform
        expect(photo.reload).to be_held
        decide(photo, "allow", token: token)
        expect(response).to have_http_status(:conflict)
        expect(photo.reload).to be_held
      end
    end

    it "keeps cleanup durable when rejection fails to delete files and the creator removes the asset" do
      photo = upload
      keys = photo.variants.values.pluck("key") + [ photo.upload_key ]
      allow(storage).to receive(:delete).and_raise(IOError)
      decide(photo, "remove")
      expect(photo.reload.status).to eq("failed")
      photo.destroy!
      expect(MediaFileCleanup.sole.variant_keys).to match_array(keys - [ photo.upload_key ])
      allow(storage).to receive(:delete).and_call_original
      MediaSafetyRecoveryJob.new.perform
      expect(keys.map { |key| storage.head(key) }).to all(be_nil)
      expect(MediaFileCleanup.count).to eq(0)
    end

    it "preserves escalated originals and removes review files even during an intake pause" do
      photo = upload
      keys = photo.variants.values.pluck("key")
      ENV["MEDIA_UPLOADS_ENABLED"] = "false"
      vault = instance_double(ChildSafety::Vault)
      allow(ChildSafety::Vault).to receive(:new).and_return(vault)
      expect(vault).to receive(:preserve!) { |_, path| expect(File.binread(path)).to eq(bytes) }
      decide(photo, "escalate")
      expect(photo.reload).to have_attributes(status: "failed", variants: {}, placeholder: nil)
      expect(MediaSafetyCase.sole).to have_attributes(signal: "manual", provider_reference: "admin-#{reviewer.id}",
        preserved_at: be_present, alerted_at: be_present, source_removed_at: be_present)
      expect(keys.map { |key| storage.head(key) }).to all(be_nil)
      expect(storage.head(photo.upload_key)).to be_nil
      decide(photo, "allow")
      expect(response).to have_http_status(:not_found)
    end

    it "does not generate a preview or a reviewable photo on AWS failure" do
      client.stub_responses(:detect_moderation_labels, Timeout::Error)
      start(size: bytes.bytesize)
      photo = creator.media_assets.sole
      storage.write(photo.upload_key, bytes)
      photo.update!(status: "uploaded")
      expect { MediaProcessJob.new.perform(photo.id) }.to raise_error(Timeout::Error)
      expect(photo.reload).to have_attributes(status: "processing", variants: {})
      expect(MediaAsset.reviewable_by(reviewer)).to be_empty
    end
  end
end
