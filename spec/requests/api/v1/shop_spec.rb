require "rails_helper"

RSpec.describe "Creator shop", type: :request do
  include AuthHelpers

  let!(:profile) { make_members_creator }
  let(:owner) { profile.user }
  let(:fan) { create(:user, onboarding: "fan") }
  let(:other) { create(:user) }
  let(:account) { account_of(profile) }
  let(:attributes) { { kind: "download", title: "Field guide", amount_cents: 1200, description: "2026 edition", published: true } }
  let(:pdf) { "%PDF-1.4\nprivate contents" }

  around do |example|
    Dir.mktmpdir do |dir|
      MediaStorage.backend = MediaStorage::Local.new(dir)
      example.run
    ensure
      MediaStorage.backend = nil
    end
  end

  before do
    stub_checkout_session_create
    configure_connect_test_accounts
  end

  def file(bytes = pdf)
    Rack::Test::UploadedFile.new(StringIO.new(bytes), "application/pdf", original_filename: "guide.pdf")
  end

  def listing(kind = "download")
    data = kind == "download" ? { file: file } : { delivery_days: 7 }
    post "/api/v1/shop_listings", params: attributes.merge(data, kind: kind), headers: auth_headers(owner)
    expect(response).to have_http_status(:ok), response.body
    profile.shop_listings.last
  end

  def buy(item, user: fan, **params)
    post "/api/v1/shop_listings/#{item.id}/checkout", params: { version: item.lock_version }.merge(params),
         headers: user ? auth_headers(user) : {}, as: :json
  end

  def paid(order, **params)
    session_payload(order, metadata: { kind: "shop", order_id: order.id.to_s }, **params)
  end

  def complete(order, **params)
    post_connect_event("checkout.session.completed", paid(order, **params), account: account)
    expect(response).to have_http_status(:ok)
    order.reload
  end

  def channel(item, name, as: owner)
    post "/api/v1/shop_listings/#{item.id}/channels", params: { name: name }, headers: auth_headers(as), as: :json
    response.parsed_body
  end

  def report(**params)
    get "/api/v1/shop_listings/report", params: params, headers: auth_headers(owner)
    expect(response).to have_http_status(:ok), response.body
    response.parsed_body.fetch("rows")
  end

  it "creates a permanent short URL, follows a renamed handle and respects visibility and governance" do
    item = listing
    link = item.product_link
    expect(link.user).to eq(owner)
    get "/api/v1/profiles/maria"
    expect(response.parsed_body["shop"].sole["short_url"]).to eq(link.thinly_url)
    expect(response.parsed_body["shop"].sole).not_to have_key("channels")
    profile.update!(handle: "maria.art")
    expect(link.reload.original_url).to eq("#{profile.public_url}?item=#{item.id}#shop")
    path = "/#{link.lookup_code}"
    get path, headers: { "User-Agent" => CampaignHelpers::BROWSER_UA }
    expect(response.location).to start_with("#{profile.public_url}?item=#{item.id}&tly_cid=").and end_with("#shop")
    expect(response.headers["Cache-Control"]).to include("no-store")
    item.update!(published: false)
    get path
    expect(response).to redirect_to(link_not_found_path)
    item.update!(published: true, title: "New title")
    expect(item.reload.channel_links.sole.lookup_code).to eq(link.lookup_code)
    patch "/api/v1/links/#{link.lookup_code}/governance/destination", params: { destination_url: "https://example.org" }, headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    delete "/api/v1/links/#{link.lookup_code}", headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    link.reload.update!(state: "paused")
    get path
    expect(response).to redirect_to(link_not_found_path)
    get "/api/v1/profiles/maria"
    expect(response).to have_http_status(:not_found)
    get "/api/v1/profiles/maria.art"
    expect(response.parsed_body["shop"].sole["short_url"]).to be_nil
  end

  it "reuses channels, counts each additional link once and restricts creation, QR and reports to the creator" do
    item = listing
    channel(item, "Instagram", as: other)
    expect(response).to have_http_status(:not_found)
    channel(item, " ")
    expect(response).to have_http_status(:unprocessable_content)
    data = channel(item, "Instagram bio")
    expect(data).to include("name" => "Instagram bio", "active" => true)
    expect(channel(item, "  instagram   BIO ")).to eq(data)
    expect(owner.plan.links_created_within_last_30_days).to eq(1)
    get "/api/v1/shop_listings", headers: auth_headers(owner)
    expect(response.parsed_body["listings"].sole["channels"].last).to eq(data)
    qr = "/api/v1/shop_listings/#{item.id}/channels/#{data.fetch('code')}/qr"
    get qr, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
    require "rqrcode"
    expect(RQRCode::QRCode).to receive(:new).with("#{data.fetch('short_url')}?r=qr", level: :m).and_call_original
    get qr, headers: auth_headers(owner)
    expect(response.media_type).to eq("image/svg+xml")
    expect(response.body).to include("<svg", "<path")
    get "/api/v1/shop_listings/report", params: { listing_id: item.id }, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
    owner.plan.update!(links: 1)
    channel(item, "Print")
    expect(response).to have_http_status(:too_many_requests)
    expect(item.channel_links.count).to eq(2)
  end

  it "splits paid QR orders from clicks, ignores bots, and reconciles refunds against seller-only sources" do
    item = listing("commission")
    path = "/" + channel(item, "Studio poster").fetch("code")
    browser = { "User-Agent" => CampaignHelpers::BROWSER_UA }
    get path, headers: browser
    get "#{path}?r=qr", headers: { "User-Agent" => CampaignHelpers::BOT_UA }
    get "#{path}?r=qr", headers: browser
    cid = URI.decode_www_form(URI.parse(response.location).query).to_h.fetch("tly_cid")
    buy(item, brief: "Sunrise", cid: cid)
    expect(report.sum { |row| row["qr_sales"] }).to eq(0)
    order = ShopOrder.sole
    2.times { complete(order) }
    expect(report(listing_id: item.id).first).to include("name" => "Studio poster", "clicks" => 1, "scans" => 1,
                                                       "sales" => 0, "qr_sales" => 1, "revenue_cents" => 0, "qr_cents" => 1200)
    get "/api/v1/shop_orders?view=sales", headers: auth_headers(owner)
    expect(response.parsed_body["orders"].sole["source"]).to eq("label" => "Studio poster", "qr" => true)
    get "/api/v1/shop_orders", headers: auth_headers(fan)
    expect(response.parsed_body["orders"].sole).not_to have_key("source")
    order.refund!(300)
    expect(report.first["qr_cents"]).to eq(900)
    order.refund!(1200)
    expect(report.first).to include("qr_cents" => 0, "qr_sales" => 0, "scans" => 1)
  end

  it "groups named links across items but isolates currencies, dates, and unrelated product clicks" do
    item = listing
    second = listing("commission")
    code = channel(item, "Newsletter").fetch("code")
    code2 = channel(second, "newsletter").fetch("code")
    click = Click.create!(link: Link.find_by!(lookup_code: code), uid: "Newsletter123", is_bot: false)
    Click.create!(link: Link.find_by!(lookup_code: code2), is_bot: false)
    buy(item, cid: click.uid)
    order = ShopOrder.sole
    complete(order)
    order.update!(paid_at: 10.days.ago)
    buy(second, brief: "My idea", cid: click.uid)
    complete(ShopOrder.last)
    expect(report.first).to include("clicks" => 2, "sales" => 1, "revenue_cents" => 1200)
    expect(report(period: "7").first).to include("kind" => "unattributed", "revenue_cents" => 1200)
    second.update!(currency: "EUR")
    expect(report(currency: "USD").first).to include("clicks" => 1, "sales" => 1)
    expect(report(listing_id: item.id).size).to eq(2)
  end

  it "reconciles late clicks exactly once, even after a partial refund" do
    item = listing
    buy(item, cid: "LateClick345")
    order = ShopOrder.sole
    Sidekiq::Testing.fake! { complete(order) }
    order.refund!(500)
    expect(report.first["kind"]).to eq("unattributed")
    Click.create!(link: item.product_link, uid: "LateClick345", is_bot: false)
    2.times { ShopAttributionJob.new.perform(order.id) }
    expect(Conversion.where(source: "shop").sole.value_cents).to eq(700)
    expect(report.sole).to include("name" => "Product link", "sales" => 1, "revenue_cents" => 700)
  end

  it "saves drafts, scopes edits and never exposes filenames or storage keys on the profile" do
    item = listing
    expect(item.file_key).to start_with("media/private/")
    get "/api/v1/profiles/maria"
    expect(response.parsed_body["shop"].sole).to include("title" => "Field guide", "version" => 0)
    expect(response.body).not_to include(item.file_key, "guide.pdf")
    patch "/api/v1/shop_listings/#{item.id}", params: { published: false, version: 0 }, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
    patch "/api/v1/shop_listings/#{item.id}", params: { published: false, version: 0 }, headers: auth_headers(owner)
    expect(response.parsed_body["listings"].sole["published"]).to be(false)
    get "/api/v1/profiles/maria"
    expect(response.parsed_body["shop"]).to be_empty
    buy(item)
    expect(response).to have_http_status(:not_found)
  end

  it "rejects fake files, non-creators, and publishing without an active connected account" do
    post "/api/v1/shop_listings", params: attributes.merge(file: file("hello")), headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    post "/api/v1/shop_listings", params: attributes, headers: auth_headers(fan)
    expect(response).to have_http_status(:forbidden)
    owner.creator_account.update!(charges_enabled: false)
    post "/api/v1/shop_listings", params: attributes.merge(file: file), headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    post "/api/v1/shop_listings", params: attributes.merge(file: file, published: false), headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    expect(ShopListing.count).to eq(1)
  end

  describe "guest downloads" do
    let(:key) { SecureRandom.uuid }
    let(:email) { "Guest@example.org" }
    let!(:item) { listing }
    let(:mailbox) { ActionMailer::Base.deliveries }

    before { mailbox.clear }

    def guest_order(**attributes)
      buy(item, user: nil, guest_key: key, **attributes)
      expect(response).to have_http_status(:created), response.body
      ShopOrder.sole
    end

    def guest_token
      message = mailbox.reverse.find { |mail| mail.to == [ email ] }
      link = message.text_part.body.decoded[%r{https?://\S+/shop/download#token=\S+}]
      expect(message.html_part.body.decoded).to include(link)
      name, token = URI.decode_www_form(URI.parse(link).fragment).sole
      expect(name).to eq("token")
      token
    end

    def redeem(token)
      post "/shop/download", params: { token: token }
    end

    it "asks Stripe for the address, credits the click and emails the paid revision once without registering a buyer" do
      click = Click.create!(link: item.product_link, uid: "GuestDownload123", is_bot: false, source: "qr")
      count = User.count
      order = guest_order(cid: click.uid, amount_cents: 1, email: "ignored@example.org")
      expect(last_checkout[:params]).not_to have_key(:customer_email)
      expect(last_checkout[:params][:success_url]).to include("shop=guest&session_id=")
      expect(order).to have_attributes(buyer_id: nil, guest_email: nil, amount_cents: 1200)
      complete(order, payment_status: "unpaid")
      expect(mailbox).to be_empty
      perform_enqueued_jobs do
        2.times { complete(order, customer_details: { email: email }) }
      end
      expect(order.guest_email).to eq(email)
      expect(User.count).to eq(count)
      expect(mailbox.count { |mail| mail.to == [ email ] }).to eq(1)
      expect(report.first["qr_sales"]).to eq(1)
      token = guest_token
      patch "/api/v1/shop_listings/#{item.id}", params: { version: 0, file: file("#{pdf} new"), published: false }, headers: auth_headers(owner)
      get "/shop/download"
      expect(response.body).to include("Download file")
      expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      redeem(token)
      expect(response.body).to eq(pdf)
      expect(response.headers["Content-Disposition"]).to include("attachment", "guide.pdf")
      expect(response.headers["Cache-Control"]).to include("no-store")
      get "/api/v1/shop_orders?view=sales", headers: auth_headers(owner)
      expect(response.body).not_to include(email, key, token)
      order.refund!(25)
      redeem(token)
      expect(response.body).to eq(pdf)
      order.refund!(1200)
      redeem(token)
      expect(response).to have_http_status(:not_found)
      expect { perform_enqueued_jobs { post "/shop/download/resend", params: { email: email, order: order.id } } }.not_to change(mailbox, :size)
    end

    it "confirms against Stripe without exposing the email, file or buyer session" do
      order = guest_order
      session = Stripe::Checkout::Session.construct_from(paid(order, customer_details: { email: email }))
      allow(Stripe::Checkout::Session).to receive(:retrieve).with(session.id, { stripe_account: account }).and_return(session)
      perform_enqueued_jobs do
        get "/api/v1/shop_orders/confirm", params: { guest: "1", session_id: session.id }
      end
      expect(response.parsed_body).to eq("status" => "paid", "order_number" => order.id)
      expect(guest_token).to be_present
      [ order.id.to_s, key, session.id, guest_token + "tampered", order.signed_id(purpose: :other) ].each do |invalid|
        redeem(invalid)
        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(pdf)
      end
      get "/api/v1/shop_orders/#{order.id}/download", headers: auth_headers(fan)
      expect(response).to have_http_status(:not_found)
    end

    it "expires links and only reissues them to the original checkout address" do
      order = guest_order
      perform_enqueued_jobs { complete(order, customer_details: { email: email }) }
      token = guest_token
      travel_to(49.hours.from_now) do
        redeem(token)
        expect(response).to have_http_status(:not_found)
        expect(response.body).to include("no longer valid")
        expect do
          perform_enqueued_jobs { post "/shop/download/resend", params: { email: "other@example.org", order: order.id } }
        end.not_to change(mailbox, :size)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Check your inbox")
        expect do
          perform_enqueued_jobs { post "/shop/download/resend", params: { email: email.downcase, order: "##{order.id}" } }
        end.to change(mailbox, :size).by(1)
        expect(response.body).to include("Check your inbox")
        redeem(guest_token)
        expect(response.body).to eq(pdf)
      end
    end

    it "keeps commissions and member orders out of the guest endpoints" do
      buy(listing("commission"), user: nil, guest_key: key, brief: "A brief")
      expect(response).to have_http_status(:unauthorized)
      buy(item, user: nil, guest_key: "bad")
      expect(response).to have_http_status(:unprocessable_content)
      buy(item, guest_key: key)
      order = ShopOrder.sole
      expect(order.guest_key).to be_nil
      complete(order)
      get "/api/v1/shop_orders/confirm", params: { guest: "1", session_id: order.stripe_checkout_session_id }
      expect(response).to have_http_status(:not_found)
      redeem(order.signed_id(purpose: ShopOrder::GUEST_LINK_PURPOSE))
      expect(response).to have_http_status(:not_found)
    end

    it "waits for async payment and a usable address without accepting a browser-supplied recipient" do
      order = guest_order(email: "ignored@example.org")
      complete(order, payment_status: "unpaid")
      event = "checkout.session.async_payment_succeeded"
      event_id = post_connect_event(event, paid(order, customer_details: nil), account: account)
      expect(response).to have_http_status(:internal_server_error)
      expect(order.reload.status).to eq("pending")
      expect(mailbox).to be_empty
      payload = paid(order, customer_details: nil, customer_email: email)
      perform_enqueued_jobs { post_connect_event(event, payload, account: account, id: event_id) }
      expect(response).to have_http_status(:ok)
      expect(order.reload.guest_email).to eq(email)
      expect(guest_token).to be_present
    end

    it "does not deliver failed or expired guest checkouts" do
      order = guest_order
      post_connect_event("checkout.session.async_payment_failed", paid(order, payment_status: "unpaid"), account: account)
      expect(order.reload.status).to eq("failed")
      perform_enqueued_jobs { complete(order, customer_details: { email: email }) }
      expect(mailbox).to be_empty
      buy(item, user: nil, guest_key: key)
      retry_order = ShopOrder.last
      expect(retry_order).not_to eq(order)
      post_connect_event("checkout.session.expired", paid(retry_order, status: "expired", payment_status: "unpaid"), account: account)
      expect(retry_order.reload.status).to eq("failed")
      expect(ShopOrder.redeemable).to be_empty
    end

    it "resumes only the same browser's open checkout, never another guest's" do
      order = guest_order
      session = Stripe::Checkout::Session.construct_from(id: order.stripe_checkout_session_id, status: "open", url: "https://checkout.stripe.com/test")
      allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(session)
      expect(guest_order).to eq(order)
      buy(item, user: nil, guest_key: SecureRandom.uuid)
      expect(ShopOrder.count).to eq(2)
      expect(@checkout_calls.size).to eq(2)
    end
  end

  it "rejects missing guest references, self, blocked, stale and closed checkouts" do
    item = listing
    buy(item, user: nil)
    expect(response).to have_http_status(:unauthorized)
    buy(item, user: owner)
    expect(response).to have_http_status(:unprocessable_content)
    Block.create!(blocker: owner, blocked: other)
    buy(item, user: other)
    expect(response).to have_http_status(:unprocessable_content)
    buy(item, version: 5)
    expect(response).to have_http_status(:unprocessable_content)
    profile.update!(privacy: { "is_public" => false })
    buy(item)
    expect(response).to have_http_status(:unprocessable_content)
    expect(ShopOrder.count).to be_zero
  end

  it "prices server-side and unlocks the purchased revision only for that buyer, even after unpublishing" do
    item = listing
    buy(item, amount_cents: 1, currency: "CAD", buyer_id: other.id)
    expect(response).to have_http_status(:created), response.body
    order = ShopOrder.sole
    expect(order.buyer).to eq(fan)
    expect(last_checkout[:params][:line_items].sole[:price_data]).to include(unit_amount: 1200, currency: "usd")
    expect(last_checkout[:params][:payment_intent_data]).to include(application_fee_amount: 60)
    expect(last_checkout[:options][:stripe_account]).to eq(account)

    path = "/api/v1/shop_orders/#{order.id}/download"
    get path, headers: auth_headers(fan)
    expect(response).to have_http_status(:not_found)
    patch "/api/v1/shop_listings/#{item.id}", params: { version: 0, file: file("#{pdf} revision"), published: false }, headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    expect(item.reload.file_key).not_to eq(order.file_key)
    complete(order)
    expect(order.status).to eq("delivered")
    get path, headers: auth_headers(fan)
    expect(response.body).to eq(pdf)
    expect(response.headers["Cache-Control"]).to include("no-store")
    get path, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
    expect(Support.count).to be_zero
  end

  it "requires the original account, session, amount, currency and settled payment; a refund cannot be undone by replay" do
    item = listing
    buy(item)
    order = ShopOrder.sole
    post_connect_event("checkout.session.completed", paid(order), account: "acct_other")
    expect(order.reload.status).to eq("pending")
    complete(order, amount_total: 9)
    complete(order, currency: "eur")
    complete(order, payment_status: "unpaid")
    complete(order, id: "cs_different")
    expect(order.status).to eq("pending")
    complete(order)
    expect(order.status).to eq("delivered")
    buy(item)
    expect(response).to have_http_status(:unprocessable_content)
    charge = { id: "ch_1", payment_intent: order.stripe_payment_intent_id }
    post_connect_event("charge.refunded", charge.merge(amount_refunded: 500), account: account)
    expect(order.reload).to be_downloadable
    post_connect_event("charge.refunded", charge.merge(amount_refunded: 1200), account: account)
    complete(order)
    expect(order.status).to eq("refunded")
    get "/api/v1/shop_orders/#{order.id}/download", headers: auth_headers(fan)
    expect(response).to have_http_status(:not_found)
  end

  it "credits the creator's campaign exactly once and subtracts refunds without touching tips" do
    link = launch_campaign(owner).channels.first.links.first
    click = Click.create!(link: link, uid: "CampaignClick456", is_bot: false)
    buy(listing, cid: click.uid)
    order = ShopOrder.sole
    2.times { complete(order) }
    sale = Conversion.where(source: "shop").sole
    expect(sale).to have_attributes(link: link, campaign_channel: link.campaign_channel, value_cents: 1200, event_name: "download_sale")
    refund = { id: "ch_2", payment_intent: order.stripe_payment_intent_id }
    post_connect_event("charge.refunded", refund.merge(amount_refunded: 400), account: account)
    expect(sale.reload.value_cents).to eq(800)
    post_connect_event("charge.refunded", refund.merge(amount_refunded: 1200), account: account)
    expect(Conversion.where(source: "shop")).to be_empty
  end

  it "does not attribute an order to another creator's link" do
    click = Click.create!(link: create(:link, user: other), uid: "OtherClick456", is_bot: false)
    buy(listing, cid: click.uid)
    expect(ShopOrder.sole.click_id).to be_nil
  end

  it "keeps an early refund final even if new checkouts have been disabled" do
    buy(listing)
    allow(SupportPayments).to receive(:enabled?).and_call_original
    expect(SupportPayments.enabled?).to be(false)
    order = ShopOrder.sole
    session = Stripe::Checkout::Session.construct_from(paid(order))
    allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(session)
    refund = { id: "ch_3", payment_intent: session.payment_intent, metadata: session.metadata.to_hash, amount_refunded: order.amount_cents }
    post_connect_event("charge.refunded", refund, account: account)
    expect(response).to have_http_status(:ok)
    complete(order)
    expect(order.status).to eq("refunded")
    expect(order).not_to be_downloadable
  end

  it "leaves a pending refund retryable until the split account is configured" do
    buy(listing)
    order = ShopOrder.sole
    session = Stripe::Checkout::Session.construct_from(paid(order))
    refund = { id: "ch_4", payment_intent: session.payment_intent, metadata: session.metadata.to_hash, amount_refunded: order.amount_cents }
    ENV["STRIPE_SPLIT"] = "false"
    allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(session)
    event_id = post_connect_event("charge.refunded", refund, account: account)
    expect(response).to have_http_status(:internal_server_error)
    expect(Stripe::Checkout::Session).not_to have_received(:retrieve)

    ENV["STRIPE_SPLIT"] = "true"
    post_connect_event("charge.refunded", refund, account: account, id: event_id)
    expect(response).to have_http_status(:ok)
    complete(order)
    expect(order.status).to eq("refunded")
  end

  it "reuses an open payment and confirms once from Stripe when the buyer returns" do
    item = listing
    buy(item)
    order = ShopOrder.sole
    open_session = Stripe::Checkout::Session.construct_from(id: order.stripe_checkout_session_id, status: "open", url: "https://checkout.stripe.com/open")
    allow(Stripe::Checkout::Session).to receive(:retrieve).with(order.stripe_checkout_session_id, { stripe_account: account })
      .and_return(open_session, Stripe::Checkout::Session.construct_from(paid(order)))
    buy(item)
    expect(response.parsed_body["url"]).to end_with("/open")
    expect(ShopOrder.count).to eq(1)
    path = "/api/v1/shop_orders/confirm?session_id=#{order.stripe_checkout_session_id}"
    get path, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
    get path, headers: auth_headers(fan)
    expect(response.parsed_body["status"]).to eq("paid")
    expect(response.body).not_to include(order.file_key)
    at = order.reload.paid_at
    complete(order)
    expect(order.paid_at).to eq(at)
  end

  it "keeps briefs private and allows only the seller to start and deliver a paid commission once" do
    item = listing("commission")
    buy(item)
    expect(response).to have_http_status(:unprocessable_content)
    buy(item, brief: "Blue portrait")
    order = ShopOrder.sole
    path = "/api/v1/shop_orders/#{order.id}"
    patch path, params: { step: "start" }, headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    complete(order)
    get "/api/v1/shop_orders?view=sales", headers: auth_headers(owner)
    expect(response.parsed_body["orders"].sole).to include("brief" => "Blue portrait", "status" => "paid")
    get "/api/v1/shop_orders", headers: auth_headers(other)
    expect(response.parsed_body["orders"]).to be_empty
    patch path, params: { step: "deliver", file: file }, headers: auth_headers(fan)
    expect(response).to have_http_status(:not_found)
    patch path, params: { step: "start" }, headers: auth_headers(owner)
    expect(order.reload.status).to eq("in_progress")
    patch path, params: { step: "deliver", file: file }, headers: auth_headers(owner)
    expect(order.reload.status).to eq("delivered")
    patch path, params: { step: "deliver", file: file }, headers: auth_headers(owner)
    expect(response).to have_http_status(:unprocessable_content)
    get "#{path}/download", headers: auth_headers(fan)
    expect(response.body).to eq(pdf)
  end

  it "lets a creator without a support page save drafts when Stripe's currency isn't supported" do
    profile.support_page&.destroy!
    owner.creator_account.update!(default_currency: "SEK")
    post "/api/v1/shop_listings", params: attributes.merge(file: file, published: false), headers: auth_headers(owner)
    expect(response).to have_http_status(:ok), response.body
    expect(response.parsed_body["currency"]).to eq("USD")
    owner.creator_account.update!(default_currency: "EUR")
    post "/api/v1/shop_listings", params: attributes.merge(file: file, published: false), headers: auth_headers(owner)
    expect(profile.shop_listings.order(:id).pluck(:currency)).to eq(%w[USD EUR])
  end

  it "deletes a creator account with paid and open orders, and every private file they kept" do
    stored = ->(key) { MediaStorage.backend.root.join(key).exist? }
    item = listing
    buy(item)
    complete(ShopOrder.sole)
    sold_key = item.file_key
    patch "/api/v1/shop_listings/#{item.id}", params: { file: file("%PDF-1.4\nsecond edition"), version: item.reload.lock_version },
          headers: auth_headers(owner)
    expect(response).to have_http_status(:ok), response.body
    current_key = item.reload.file_key
    buy(listing("commission"), brief: "A portrait")
    expect(ShopOrder.pluck(:status)).to contain_exactly("delivered", "pending")
    expect([ sold_key, current_key ].map(&stored)).to eq([ true, true ])
    allow(Stripe::Customer).to receive(:retrieve).and_return(instance_double(Stripe::Customer, delete: true))

    owner.reload.destroy!

    expect(ShopListing.count + ShopOrder.count).to eq(0)
    expect([ sold_key, current_key ].map(&stored)).to eq([ false, false ])
  end

  it "queues click matching when a refund settles the order in the same webhook" do
    buy(listing, cid: "QueuedClick789")
    order = ShopOrder.sole
    session = Stripe::Checkout::Session.construct_from(paid(order))
    allow(Stripe::Checkout::Session).to receive(:retrieve).and_return(session)
    refund = { id: "ch_6", payment_intent: session.payment_intent, metadata: session.metadata.to_hash, amount_refunded: 500 }
    Sidekiq::Testing.fake! do
      ShopAttributionJob.clear
      post_connect_event("charge.refunded", refund, account: account)
      expect(response).to have_http_status(:ok)
      expect(order.reload).to have_attributes(status: "delivered", refunded_cents: 500, click_uid: "QueuedClick789")
      expect(ShopAttributionJob.jobs.map { |job| job["args"] }).to eq([ [ order.id ] ])
    end
  end

  it "retries a sale's conversion when writing it fails, without undoing the payment" do
    item = listing
    click = Click.create!(link: item.product_link, uid: "FlakyWrite123", is_bot: false)
    buy(item, cid: click.uid)
    order = ShopOrder.sole
    writes = 0
    allow(Conversion).to receive(:record_for_click!).and_wrap_original do |original, *args, **options|
      writes += 1
      raise ActiveRecord::StatementTimeout, "busy" if writes == 1

      original.call(*args, **options)
    end
    Sidekiq::Testing.fake! do
      ShopAttributionJob.clear
      complete(order)
      expect(order).to have_attributes(status: "delivered", click_id: click.id, click_uid: nil)
      expect(Conversion.where(source: "shop")).to be_empty
      ShopAttributionJob.drain
    end
    expect(Conversion.where(source: "shop").sole).to have_attributes(click_id: click.id, value_cents: 1200)
    ShopAttributionJob.new.perform(order.id)
    expect(writes).to eq(2)
  end
end
