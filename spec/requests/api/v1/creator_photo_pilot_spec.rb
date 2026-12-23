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

  before do
    profile.enable_feature!(:photo_uploads)
    stub_const("ENV", ENV.to_h.except("HIVE_CSA_PROJECT_ID", "HIVE_CSA_API_KEY").merge(
      "MEDIA_BUCKET" => "creator-store", "MEDIA_UPLOADS_ENABLED" => "true", "MEDIA_REGION" => "us-east-1",
      "MEDIA_MODERATION" => "rekognition", "CHILD_SAFETY_PROVIDER" => "manual_review",
      "CHILD_SAFETY_EMAIL" => "safety@example.org", "CHILD_SAFETY_ADMIN_IDS" => "#{reviewer.id},#{backup.id}",
      "CHILD_SAFETY_BUCKET" => "separate-vault", "CHILD_SAFETY_RUNBOOK_APPROVED" => "true",
      "CHILD_SAFETY_KMS_KEY_ARN" => "arn:aws:kms:us-east-1:123456789012:key/test-key"
    ))
    allow(Rails.env).to receive(:production?).and_return(true)
    allow(MediaStorage).to receive(:backend).and_return(storage)
    allow(MediaModeration).to receive(:current).and_return(MediaModeration::Rekognition.new(client: client))
    expect(ChildSafety::HiveCombined).not_to receive(:new)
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

  def upload
    start(size: bytes.bytesize)
    photo = MediaAsset.find(response.parsed_body.dig("media", "id"))
    storage.write(photo.upload_key, bytes)
    post "/api/v1/media/#{photo.id}/complete", headers: auth_headers(creator)
    expect(response).to have_http_status(:accepted)
    expect(photo.reload).to be_held
    photo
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

  describe "review", if: PhotoFixtures.imagemagick? do
    it "keeps even clean photos private until a responder allows them, then releases the cover" do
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
      client.stub_responses(:detect_moderation_labels, { moderation_labels: [ { name: "Violence", confidence: 96.0 } ] })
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
