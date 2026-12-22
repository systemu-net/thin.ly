require "rails_helper"

# The setup steps at the top of Home (PageSetup), served with the rest of the
# morning brief at GET /api/v1/today.
RSpec.describe "Home's setup steps", type: :request do
  let(:user) { create(:user, :with_generated_avatar) }
  let(:profile) { user.profile }

  def setup_json
    get "/api/v1/today", headers: auth_headers(user)
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def setup = setup_json["setup"]

  def steps = setup["steps"].to_h { |step| [ step["key"], step["done"] ] }

  # A short link of this account's that leads to its page.
  def page_link(url = profile.public_url) = user.links.create!(original_url: url, title: "My page")

  def finish_page
    patch "/api/v1/user/avatar", params: { avatar: fixture_file_upload("test_avatar.jpg", "image/jpeg") }, headers: auth_headers(user)
    expect(response).to have_http_status(:ok)
    profile.update!(bio: "I make ceramics.", socials: { "instagram" => "maria.makes" })
  end

  context "with payments switched on" do
    before { enable_support_payments }

    it "starts a new creator at the first of four steps, every one of them to do" do
      body = setup_json

      expect(body["setup"]).to include(
        "payments" => true, "done" => 0, "total" => 4, "next" => "page",
        "page" => { "handle" => profile.handle, "url" => profile.public_url, "public" => true,
                    "photo" => false, "bio" => false, "links" => 0 },
        "stripe" => { "connected" => false, "ready" => false },
        "support_on" => false,
        "share" => { "link" => nil, "qr" => false, "scans" => 0, "opens" => 0, "followers" => 0 },
        "supporters" => 0, "member_payments" => 0, "earned_cents" => 0, "currency" => "USD"
      )
      expect(body["setup"]["steps"].map { |step| step["key"] }).to eq(%w[page support share first_support])
      expect(steps.values).to all(be(false))
      expect(body["summary"]).to eq("A quiet start. The steps below take your page to its first supporter.")
    end

    it "leaves the page and Support out of today's plan: the steps above it show them" do
      keys = setup_json["plan"].map { |task| task["key"] }
      expect(keys).to include("first_link")
      expect(keys).not_to include("first_page", "first_support")
    end

    it "marks the page done once it has a photo of its own, a bio and a link, and is public" do
      # The pattern every account starts with is not a photo.
      expect(user.avatar).to be_present
      expect(setup.dig("page", "photo")).to be(false)

      finish_page
      expect(setup["page"]).to include("photo" => true, "bio" => true, "links" => 1)
      expect(steps["page"]).to be(true)

      profile.update!(privacy: profile.privacy.merge("is_public" => false))
      expect(setup.dig("page", "public")).to be(false)
      expect(steps["page"]).to be(false)
    end

    it "counts the page's links that show, not hidden or paused ones" do
      shown = user.links.create!(original_url: "https://shop.example.com", title: "Shop")
      hidden = user.links.create!(original_url: "https://old.example.com", title: "Old")
      paused = user.links.create!(original_url: "https://soon.example.com", title: "Soon")
      profile.profile_links.create!(link: shown, position: 0)
      profile.profile_links.create!(link: hidden, position: 1, visible: false)
      profile.profile_links.create!(link: paused, position: 2)
      paused.update_columns(state: "paused")

      expect(setup.dig("page", "links")).to eq(1)
    end

    it "takes the photo back off when it's removed" do
      finish_page
      delete "/api/v1/user/avatar", headers: auth_headers(user)
      expect(user.reload.avatar_uploaded_at).to be_nil
      expect(setup.dig("page", "photo")).to be(false)
    end

    it "marks Support done only when Stripe can take payments and Support is on" do
      CreatorAccount.create!(user: user, stripe_account_id: "acct_half_#{user.id}", details_submitted: false, charges_enabled: false)
      expect(setup["stripe"]).to eq("connected" => true, "ready" => false)
      expect(steps["support"]).to be(false)

      user.creator_account.update!(details_submitted: true, charges_enabled: true)
      profile.create_support_page!(enabled: false)
      expect(setup).to include("stripe" => { "connected" => true, "ready" => true }, "support_on" => false)
      expect(steps["support"]).to be(false)

      profile.support_page.update!(enabled: true)
      expect(setup["support_on"]).to be(true)
      expect(steps["support"]).to be(true)
    end

    it "marks the page shared once the QR code tool has made it a QR code, and offers that link" do
      post "/api/v1/qr_codes", params: { qr_code: { original_url: profile.public_url } }, headers: auth_headers(user)
      expect(response).to have_http_status(:created)
      code = response.parsed_body.dig("qr_code", "link", "lookup_code")

      expect(setup["share"]).to include("link" => code, "qr" => true, "scans" => 0)
      expect(steps["share"]).to be(true)

      # Home then opens that link on Links, which shows the QR code it has.
      get "/api/v1/links/#{code}", headers: auth_headers(user)
      expect(response.parsed_body.dig("link", "qr_image_url")).to end_with("#{code}.svg")
    end

    it "marks the page shared when people opened a short link to it, and leaves out robots and other pages" do
      link = page_link("#{profile.public_url}?utm_source=instagram")
      elsewhere = page_link("#{profile.public_url}2")
      create(:click, link: link, is_bot: true)
      create(:click, link: elsewhere)
      expect(setup["share"]).to include("link" => link.lookup_code, "qr" => false, "opens" => 0)
      expect(steps["share"]).to be(false)

      create(:click, link: link)
      create(:click, link: link, source: "qr")
      expect(setup["share"]).to include("opens" => 2)
      expect(steps["share"]).to be(true)
    end

    it "keeps the profile QR separate from newer shop links" do
      home = page_link
      profile.shop_listings.create!(kind: "commission", title: "Portrait", description: "Ink", amount_cents: 5000,
                                     currency: "USD", delivery_days: 5)
      expect(setup.dig("share", "link")).to eq(home.lookup_code)
    end

    it "offers a working link for the QR code: one that has a QR code first, never a paused one" do
      older = page_link
      newer = page_link
      expect(setup.dig("share", "link")).to eq(newer.lookup_code)

      QrGenerator.new(nil, older.lookup_code, user.id).generate_qr_code
      expect(setup.dig("share", "link")).to eq(older.lookup_code)

      older.update_columns(state: "paused")
      expect(setup["share"]).to include("link" => newer.lookup_code, "qr" => false)
    end

    it "marks the first support received from a paid support, and the page shared with it" do
      page = make_creator_ready(user)
      create_pending_support(page, amount_cents: 1_500)
      expect(steps["first_support"]).to be(false)

      create_pending_support(page, amount_cents: 1_500).update_columns(status: "paid", paid_at: 1.day.ago)
      expect(setup).to include("supporters" => 1, "earned_cents" => 1_500)
      expect(steps).to include("support" => true, "share" => true, "first_support" => true)
    end

    it "counts a membership payment as support too, at what was kept after a refund" do
      membership = create_membership(profile)
      membership.payments.create!(amount_cents: 700, refunded_cents: 200, currency: "USD", paid_at: 1.day.ago,
                                  stripe_invoice_id: "in_test_#{SecureRandom.hex(4)}")
      # A payment refunded in full is not support.
      membership.payments.create!(amount_cents: 700, refunded_cents: 700, currency: "USD", paid_at: 2.days.ago,
                                  stripe_invoice_id: "in_test_#{SecureRandom.hex(4)}")

      expect(setup).to include("member_payments" => 1, "earned_cents" => 500)
      expect(steps["first_support"]).to be(true)
    end

    it "is all done for a creator who has been paid" do
      finish_page
      page = make_creator_ready(user)
      create_pending_support(page, amount_cents: 500).update_columns(status: "paid", paid_at: 10.days.ago)

      expect(setup).to include("done" => 4, "total" => 4, "next" => nil)
    end
  end

  context "with payments switched off" do
    it "promises no payments: only the page and sharing it" do
      make_creator_ready(user)
      body = setup_json

      expect(body["setup"]).to include("payments" => false, "total" => 2, "next" => "page")
      expect(body["setup"]["steps"].map { |step| step["key"] }).to eq(%w[page share])
      expect(body["summary"]).to eq("A quiet start. The steps below get your page ready to share.")
      expect(body["plan"].map { |task| task["key"] }).not_to include("first_support")
    end
  end
end
