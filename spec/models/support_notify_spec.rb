require "rails_helper"

# CREATOR_PAGES.md phase 1: the creator hears about a new supporter the moment
# Stripe confirms it — once, however many times it is confirmed.
RSpec.describe "Telling a creator about a new supporter" do
  let(:creator) { create(:user) }
  let(:page) { make_creator_ready(creator, handle: "maria", unit_name: "coffee", unit_price_cents: 500) }

  before { ActionMailer::Base.deliveries.clear }

  it "writes one notice and sends one email, even when the browser and the webhook both confirm" do
    support = create_pending_support(page, amount_cents: 1_500, quantity: 3, supporter_name: "Anna", message: "Love it")
    session = stripe_session_for(support)

    support.mark_paid!(session)
    support.reload.mark_paid!(session)

    notices = Notification.where(recipient: creator, kind: "support.received", subject: support)
    expect(notices.count).to eq(1)
    expect(notices.first.data).to include("name" => "Anna", "amount_cents" => 1_500)
    mails = ActionMailer::Base.deliveries.select { |mail| mail.to == [ creator.email ] }
    expect(mails.size).to eq(1)
    expect(mails.first.subject).to eq("Anna supported you — 3 coffees ($15)")
    expect(mails.first.html_part.body.to_s).to include("Love it")
  end

  it "keeps the notice but skips the email when the creator turned it off" do
    creator.update_columns(email_preferences: { "new_supporter" => false })
    support = create_pending_support(page)

    support.mark_paid!(stripe_session_for(support))

    expect(Notification.where(recipient: creator).count).to eq(1)
    expect(ActionMailer::Base.deliveries.select { |mail| mail.to == [ creator.email ] }).to be_empty
  end

  it "says nothing for a payment that isn't paid" do
    support = create_pending_support(page)

    support.mark_paid!(stripe_session_for(support, payment_status: "unpaid"))

    expect(Notification.count).to eq(0)
  end
end

RSpec.describe "GET /api/v1/notifications", type: :request do
  include AuthHelpers

  let(:creator) { create(:user) }
  let(:page) { make_creator_ready(creator, handle: "maria") }

  it "shows the creator's notices, newest first, and marks them read" do
    create_paid_support(page, supporter_name: "First")
    create_paid_support(page, supporter_name: "Second")

    get "/api/v1/notifications", headers: auth_headers(creator)
    expect(response.parsed_body["unread"]).to eq(2)
    expect(response.parsed_body["notifications"].map { |row| row["text"] })
      .to eq([ "Second supported you with $15", "First supported you with $15" ])
    expect(response.parsed_body["notifications"].first["href"]).to eq("/earnings")

    post "/api/v1/notifications/read", headers: auth_headers(creator)
    expect(response.parsed_body["unread"]).to eq(0)
  end

  it "shows nobody else's notices" do
    create_paid_support(page)

    get "/api/v1/notifications", headers: auth_headers(create(:user))

    expect(response.parsed_body["notifications"]).to eq([])
  end
end
