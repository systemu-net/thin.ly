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

  describe "the admin queue" do
    let(:admin) { create(:user, role: "admin") }
    let!(:report) { Report.create!(subject: creator.profile, reason: "scam") }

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
