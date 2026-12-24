require "rails_helper"

# CREATOR_PAGES.md §11: report and block, before anything public is posted.
RSpec.describe "Reports and blocks", type: :request do
  include AuthHelpers

  let(:creator) { create(:user) }
  let!(:page) { make_creator_ready(creator, handle: "maria") }

  before { ActionMailer::Base.deliveries.clear }

  describe "reporting a page" do
    it "takes a report from anyone, signed in or not" do
      post "/api/v1/reports", params: { handle: "maria", reason: "spam", details: "Same link in every comment" }, as: :json

      expect(response).to have_http_status(:created)
      report = Report.last
      expect(report).to have_attributes(subject: creator.profile, reason: "spam", reporter: nil, status: "open")
      expect(report.reporter_fingerprint).to be_present
      expect(report.reporter_fingerprint).not_to include("127.0.0.1")
    end

    it "remembers who reported, when signed in" do
      fan = create(:user, onboarding: "fan")

      post "/api/v1/reports", params: { handle: "maria", reason: "harassment" }, headers: auth_headers(fan), as: :json

      expect(Report.last.reporter).to eq(fan)
    end

    it "emails the admins at once about anything that may involve a child" do
      create(:user, email: "admin@example.com", role: "admin")

      post "/api/v1/reports", params: { handle: "maria", reason: "child_safety" }, as: :json

      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq([ "admin@example.com" ])
      expect(mail.subject).to include("[Urgent report] child safety")
      expect(mail.body.to_s).to include("NCMEC")
    end

    it "refuses an unknown reason, a missing page and your own page" do
      post "/api/v1/reports", params: { handle: "maria", reason: "boring" }, as: :json
      expect(response).to have_http_status(:unprocessable_content)

      post "/api/v1/reports", params: { handle: "nobody-here", reason: "spam" }, as: :json
      expect(response).to have_http_status(:not_found)

      post "/api/v1/reports", params: { handle: "maria", reason: "spam" }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "stops a flood from one place" do
      with_fake_redis do
        10.times { post "/api/v1/reports", params: { handle: "maria", reason: "spam" }, as: :json }
        expect(response).to have_http_status(:created)

        post "/api/v1/reports", params: { handle: "maria", reason: "spam" }, as: :json
        expect(response).to have_http_status(:too_many_requests)
      end
    end
  end

  describe "reporting a post" do
    let(:profile) { make_poster(creator) }
    let(:item) { publish_post(profile, caption: "Text", photos: 0) }

    def flag(post, viewer: nil)
      post "/api/v1/reports", params: { handle: "maria", post_code: post.code, reason: "spam" },
        headers: viewer ? auth_headers(viewer) : {}, as: :json
    end

    it "accepts a guest report and enforces an admin removal across restore attempts" do
      flag(item)
      expect(response).to have_http_status(:created)
      report = Report.sole
      expect(report.subject).to eq(item)
      patch "/api/v1/admin/reports/#{report.id}", params: { status: "actioned" }, headers: auth_headers(create(:user, role: "admin")), as: :json
      expect(response).to have_http_status(:ok)
      expect(item.reload).to be_archived
      expect { item.restore! }.to raise_error(ActiveRecord::RecordInvalid)
      expect(item.reload).to be_archived
    end

    it "does not expose nonpublic posts, or accept a report about your own" do
      flag(item, viewer: creator)
      expect(response).to have_http_status(:unprocessable_content)
      flag(publish_post(profile, audience: "members"))
      expect(response).to have_http_status(:not_found)
      item.archive!
      flag(item)
      expect(response).to have_http_status(:not_found)
      expect(Report.count).to eq(0)
    end
  end

  describe "the admin queue" do
    let(:admin) { create(:user, role: "admin") }
    let!(:report) { Report.create!(subject: creator.profile, reason: "scam") }

    it "hides an admin's own reports, counts and actions, even when the subject is deleted" do
      creator.update!(role: "admin")
      admin.verify_email!
      stub_const("ENV", ENV.to_h.merge("CHILD_SAFETY_ADMIN_IDS" => "#{creator.id},#{admin.id}",
        "CHILD_SAFETY_EMAIL" => creator.email))
      item = publish_post(make_poster(creator), caption: "Text", photos: 0)
      comment = Comment.create!(post: item, user: creator, body: "A reply")
      reporter = create(:user)
      sensitive = [ creator.profile, item, comment ].map do |subject|
        Report.create!(subject: subject, reporter: reporter, reason: "child_safety", details: "Private")
      end
      alerts = ActionMailer::Base.deliveries.select { |mail| mail.subject.include?("[Urgent report] child safety") }
      expect(alerts.size).to eq(3)
      alerts.each do |alert|
        expect(alert.to).to eq([ admin.email ])
        expect(alert.reply_to).to eq([ admin.email ])
        expect(alert.encoded).not_to include(reporter.email, "Private")
      end
      comment.destroy!
      get "/api/v1/admin/reports", headers: auth_headers(creator)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body).to eq("open" => 0, "reports" => [])
      [ report, *sensitive ].each do |entry|
        patch "/api/v1/admin/reports/#{entry.id}", params: { status: "dismissed" }, headers: auth_headers(creator), as: :json
        expect(response).to have_http_status(:not_found)
        expect(entry.reload.status).to eq("open")
      end
      expect { report.resolve!(by: creator, status: "dismissed") }.to raise_error(ActiveRecord::RecordNotFound)
      get "/api/v1/admin/reports", headers: auth_headers(admin)
      expect(response.parsed_body["open"]).to eq(4)
      patch "/api/v1/admin/reports/#{sensitive.last.id}", params: { status: "actioned" }, headers: auth_headers(admin), as: :json
      expect(response).to have_http_status(:ok)
      expect(sensitive.last.reload.resolved_by).to eq(admin)
    end

    it "keeps reviewer reports open and inaccessible in Creator Launch Mode without a safe escalation inbox" do
      admin.verify_email!
      profile = make_poster(admin, handle: "soleadmin")
      item = publish_post(profile, caption: "Text", photos: 0)
      comment = Comment.create!(post: item, user: admin, body: "A reply")
      allow(Rails.env).to receive(:production?).and_return(true)
      stub_const("ENV", ENV.to_h.except("CHILD_SAFETY_ESCALATION_EMAIL").merge("CHILD_SAFETY_PROVIDER" => "creator_launch",
        "CHILD_SAFETY_FOUNDER_ID" => admin.id.to_s, "CHILD_SAFETY_ADMIN_IDS" => admin.id.to_s,
        "CHILD_SAFETY_EMAIL" => "pager@example.org"))
      ActionMailer::Base.deliveries.clear

      post "/api/v1/reports", params: { handle: profile.handle, reason: "child_safety", details: "Private" },
        headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)
      entries = [ Report.last ]
      ENV["CHILD_SAFETY_ESCALATION_EMAIL"] = admin.email.upcase
      entries << Report.create!(subject: item, reason: "violence")
      ENV["CHILD_SAFETY_ESCALATION_EMAIL"] = "pager@example.org"
      entries << Report.create!(subject: comment, reason: "spam")
      comment.destroy!
      expect { ReportMailer.with(report_id: entries.first.id).urgent.deliver_now }.to raise_error(ChildSafety::Unavailable)
      expect(ActionMailer::Base.deliveries).to be_empty
      expect(Report.unresolved.where(subject_user_id: admin.id)).to match_array(entries)

      get "/api/v1/admin/reports", headers: auth_headers(admin)
      expect(response.parsed_body["open"]).to eq(1)
      expect(response.parsed_body["reports"].sole["id"]).to eq(report.id)
      entries.each do |entry|
        patch "/api/v1/admin/reports/#{entry.id}", params: { status: "dismissed" }, headers: auth_headers(admin), as: :json
        expect(response).to have_http_status(:not_found)
        expect { entry.resolve!(by: admin, status: "actioned") }.to raise_error(ActiveRecord::RecordNotFound)
        expect(entry.reload.status).to eq("open")
      end
      Report.create!(subject: creator.profile, reason: "child_safety")
      expect(ActionMailer::Base.deliveries.sole.to).to eq([ "pager@example.org" ])
    end

    it "routes even nonurgent reports about the Creator Launch Mode reviewer outside their queue, by ID only" do
      admin.verify_email!
      other = create(:user, role: "admin")
      allow(Rails.env).to receive(:production?).and_return(true)
      stub_const("ENV", ENV.to_h.merge("CHILD_SAFETY_PROVIDER" => "creator_launch", "CHILD_SAFETY_FOUNDER_ID" => admin.id.to_s,
        "CHILD_SAFETY_ADMIN_IDS" => admin.id.to_s, "CHILD_SAFETY_EMAIL" => admin.email,
        "CHILD_SAFETY_ESCALATION_EMAIL" => "independent@example.org"))
      %w[child_safety violence spam].each do |reason|
        entry = Report.create!(subject: admin.profile, reporter: creator, reason: reason, details: "Private details")
        mail = ActionMailer::Base.deliveries.last
        expect(mail.to).to eq([ "independent@example.org" ])
        expect(mail.reply_to).to eq(mail.to)
        expect(mail.body.to_s).to include("report ##{entry.id}")
        [ creator.email, "Private details", admin.email ].each { |secret| expect(mail.encoded).not_to include(secret) }
        patch "/api/v1/admin/reports/#{entry.id}", params: { status: "dismissed" }, headers: auth_headers(admin), as: :json
        expect(response).to have_http_status(:not_found)
        expect(entry.reload.status).to eq("open")
      end
      get "/api/v1/admin/reports", headers: auth_headers(admin)
      expect(response.parsed_body["open"]).to eq(1)
      expect(response.parsed_body["reports"].sole["id"]).to eq(report.id)
      get "/api/v1/admin/reports", headers: auth_headers(other)
      expect(response).to have_http_status(:not_found)
      Report.create!(subject: creator.profile, reason: "violence", details: "Sensitive report")
      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq([ admin.email ])
      expect(mail.encoded).not_to include("Sensitive report")
    end

    it "excludes the subject from urgent mail even outside the safety responder list" do
      creator.update!(role: "admin")
      admin.verify_email!
      stub_const("ENV", ENV.to_h.merge("CHILD_SAFETY_ADMIN_IDS" => admin.id.to_s, "CHILD_SAFETY_EMAIL" => creator.email.upcase))
      %w[violence child_safety].each do |reason|
        Report.create!(subject: creator.profile, reason: reason)
        expect(ActionMailer::Base.deliveries.last.to).to eq([ admin.email ])
      end
    end

    it "does not expose legacy reports with an unknown author" do
      report.update_column(:subject_user_id, nil)
      get "/api/v1/admin/reports", headers: auth_headers(admin)
      expect(response.parsed_body).to eq("open" => 0, "reports" => [])
      patch "/api/v1/admin/reports/#{report.id}", params: { status: "dismissed" }, headers: auth_headers(admin), as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "confines child-safety details and actions to named admins and sends only a reference" do
      responder = create(:user, role: "admin")
      stub_const("ENV", ENV.to_h.merge("CHILD_SAFETY_EMAIL" => "pager@example.org", "CHILD_SAFETY_ADMIN_IDS" => responder.id.to_s))
      sensitive = Report.create!(subject: creator.profile, reason: "child_safety", details: "Sensitive text")
      alert = ActionMailer::Base.deliveries.last
      expect(alert.to).to eq([ "pager@example.org" ])
      expect(alert.subject).to include("report ##{sensitive.id}")
      expect(alert.encoded).not_to include("Sensitive text", "maria")

      get "/api/v1/admin/reports", headers: auth_headers(admin)
      expect(response.parsed_body["open"]).to eq(1)
      expect(response.parsed_body["reports"].sole["open_reports_on_subject"]).to eq(1)
      patch "/api/v1/admin/reports/#{sensitive.id}", params: { status: "dismissed" }, headers: auth_headers(admin), as: :json
      expect(response).to have_http_status(:not_found)
      expect(sensitive.reload.status).to eq("open")
      get "/api/v1/admin/reports", headers: auth_headers(responder)
      expect(response.parsed_body["reports"].pluck("details")).to include("Sensitive text")
    end

    it "is invisible to everyone but admins" do
      get "/api/v1/admin/reports", headers: auth_headers(create(:user))
      expect(response).to have_http_status(:not_found)

      get "/api/v1/admin/reports", headers: auth_headers(create(:user, role: "sales"))
      expect(response).to have_http_status(:not_found)
    end

    it "lists open reports oldest first and resolves one, making the page private" do
      Report.create!(subject: creator.profile, reason: "spam")

      get "/api/v1/admin/reports", headers: auth_headers(admin)
      rows = response.parsed_body["reports"]
      expect(rows.first["id"]).to eq(report.id)
      expect(rows.first["subject"]).to include("label" => "@maria (#{creator.profile.display_name})", "href" => "/@maria")
      expect(rows.first["open_reports_on_subject"]).to eq(2)

      patch "/api/v1/admin/reports/#{report.id}", params: { status: "actioned", note: "Fake giveaway", make_page_private: true },
                                                  headers: auth_headers(admin), as: :json

      expect(response).to have_http_status(:ok)
      expect(report.reload).to have_attributes(status: "actioned", resolved_by: admin, resolution_note: "Fake giveaway")
      expect(creator.profile.reload.is_public?).to be(false)
    end
  end

  describe "blocking" do
    let(:fan) { create(:user, onboarding: "fan") }

    before { enable_support_payments }

    it "lets a creator block someone who supported them while signed in" do
      support = create_paid_support(page, supporter_user: fan, supporter_name: "Troll", message: "rude")

      post "/api/v1/blocks", params: { support_id: support.id }, headers: auth_headers(creator), as: :json

      expect(response).to have_http_status(:created)
      expect(Block.between?(creator, fan)).to be(true)
    end

    it "takes the blocked person's supports off the wall, and keeps guest supports" do
      create_paid_support(page, supporter_user: fan, supporter_name: "Troll")
      create_paid_support(page, supporter_name: "Guest")
      Block.create!(blocker: creator, blocked: fan)

      names = SupportPayments::PublicBlock.feed(page).map(&:supporter_name)

      expect(names).to eq([ "Guest" ])
    end

    it "stops the blocked person starting a new support" do
      stub_checkout_session_create
      Block.create!(blocker: creator, blocked: fan)

      post "/api/v1/profiles/maria/support", params: { quantity: 1 }, headers: auth_headers(fan), as: :json

      expect(response).to have_http_status(:forbidden)
    end

    it "links a signed-in supporter's account to their support" do
      stub_checkout_session_create

      post "/api/v1/profiles/maria/support", params: { quantity: 1 }, headers: auth_headers(fan), as: :json

      expect(response).to have_http_status(:created)
      expect(Support.last.supporter_user).to eq(fan)
      expect(Support.last.supporter_name).to eq(fan.profile.display_name)
    end

    it "tells the creator's supporters list who can be blocked, and who is" do
      signed_in = create_paid_support(page, supporter_user: fan, supporter_name: "Fan")
      guest = create_paid_support(page, supporter_name: "Guest")
      block = Block.create!(blocker: creator, blocked: fan)

      get "/api/v1/support/supporters", headers: auth_headers(creator)

      rows = response.parsed_body["supporters"].index_by { |row| row["id"] }
      expect(rows[signed_in.id]).to include("has_account" => true, "block_id" => block.id)
      expect(rows[guest.id]).to include("has_account" => false, "block_id" => nil)
    end

    it "explains that a guest can only be hidden" do
      support = create_paid_support(page, supporter_name: "Guest")

      post "/api/v1/blocks", params: { support_id: support.id }, headers: auth_headers(creator), as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("Hide their message")
    end

    it "blocks a page by handle, lists and unblocks" do
      post "/api/v1/blocks", params: { handle: "maria" }, headers: auth_headers(fan), as: :json
      expect(response).to have_http_status(:created)

      get "/api/v1/blocks", headers: auth_headers(fan)
      block = response.parsed_body["blocks"].first
      expect(block).to include("handle" => "maria")

      delete "/api/v1/blocks/#{block['id']}", headers: auth_headers(fan)
      expect(Block.count).to eq(0)
    end

    it "won't block yourself or a stranger's support" do
      post "/api/v1/blocks", params: { handle: "maria" }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:unprocessable_content)

      other_support = create_paid_support(make_creator_ready(create(:user), handle: "lena"), supporter_user: fan)
      post "/api/v1/blocks", params: { support_id: other_support.id }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:not_found)
    end
  end
end
