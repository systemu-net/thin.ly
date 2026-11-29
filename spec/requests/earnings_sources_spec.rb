require "rails_helper"

# The Earnings page's "where your supporters came from", and the MCP
# get_support_summary tool, count members as well as one-time supporters. A
# member is one supporter, at what they have paid and kept so far, filed by
# Support#source's own rules, so a support and a member who came the same way
# share one row. Members' money is reported beside the one-time totals, never
# inside them. Nothing reaches Stripe.
RSpec.describe "Earnings: where supporters and members came from", type: :request do
  let!(:profile) { make_members_creator(handle: "maria") }
  let(:creator) { profile.user }
  let(:page) { profile.support_page }
  let(:headers) { auth_headers(creator) }
  let(:bio_link) { create(:link, user: creator, title: "Instagram bio") }
  let(:no_members) { { "count" => 0, "paid_cents" => 0, "last_30_days_cents" => 0, "previous_30_days_cents" => 0 } }

  before do
    stub_const("ENV", ENV.to_h.merge("DEV_HOST" => "https://thin.ly", "SUPPORT_APP_HOST" => nil, "PROFILE_HOST" => nil))
    stub_link_jobs
    stub_membership_stripe
  end

  # A membership that paid one invoice per amount, as the webhooks leave it.
  def paid_membership(amounts: [ 700 ], on: profile, **attributes)
    membership = create_membership(on, **attributes)
    amounts.each { |cents| membership.record_payment!(Stripe::Invoice.construct_from(invoice_payload(membership, amount_paid: cents))) }
    membership.reload
  end

  def dashboard
    get "/api/v1/support", headers: headers
    expect(response).to have_http_status(:ok)
    json
  end

  def row(kind, label, amount_cents, supporters:, members:, link_id: nil, campaign_id: nil)
    { "kind" => kind, "label" => label, "amount_cents" => amount_cents, "supporters" => supporters, "members" => members,
      "link_id" => link_id, "campaign_id" => campaign_id }
  end

  describe "from a click on a campaign link" do
    let(:browser) { { "User-Agent" => CampaignHelpers::BROWSER_UA } }

    before { allow(SupportPayments).to receive(:connect_webhook_secret).and_return(SupportPaymentsHelpers::CONNECT_SECRET) }

    # Follows a short link as a person would; returns the click id the page got.
    def click_through(link)
      get "/#{link.lookup_code}", headers: browser
      expect(response.headers["Location"]).to start_with("https://thin.ly/@maria?")
      URI.decode_www_form(URI.parse(response.headers["Location"]).query).to_h.fetch("tly_cid")
    end

    it "puts a support and a member who came through the same channel in one row" do
      campaign = launch_campaign(creator, destination_url: "https://thin.ly/@maria")
      channel = campaign.channels.find_by!(key: "reddit_ads")
      link = channel.links.first

      post "/api/v1/profiles/maria/support", params: { quantity: 3, cid: click_through(link) }, as: :json
      support = Support.last
      support.mark_paid!(stripe_session_for(support))

      post "/api/v1/profiles/maria/memberships", params: { tier_id: create_tier(profile, price_cents: 500).id, cid: click_through(link) },
                                                 headers: auth_headers(create(:user, onboarding: "fan")), as: :json
      membership = Membership.last
      post_connect_event("checkout.session.completed", {
        id: membership.stripe_checkout_session_id, object: "checkout.session", mode: "subscription", status: "complete",
        payment_status: "paid", subscription: "sub_sources", customer: "cus_sources",
        metadata: { kind: "membership", membership_id: membership.id.to_s }
      }, account: account_of(profile))
      post_connect_event("invoice.paid", invoice_payload(membership.reload, amount_paid: 500), account: account_of(profile))
      expect(membership.reload).to have_attributes(campaign_channel_id: channel.id, link_id: link.id, total_paid_cents: 500)

      board = dashboard

      expect(board["sources"]).to eq([
        row("channel", "Reddit Ads · #{campaign.name}", support.amount_cents + 500, supporters: 2, members: 1, campaign_id: campaign.id)
      ])
      # The one-time figures mean what they always did; the member is beside them.
      expect(board["earnings"]).to include("total_cents" => support.amount_cents, "supporters_count" => 1)
      expect(board["earnings"]["members"]).to eq("count" => 1, "paid_cents" => 500, "last_30_days_cents" => 500, "previous_30_days_cents" => 0)
    end
  end

  describe "which members count, and for how much" do
    it "counts a member once, at what they have kept: renewals add, refunds take away" do
      create_paid_support(page, amount_cents: 1_500, link: bio_link)
      member = paid_membership(amounts: [ 700, 700 ], link: bio_link)
      member.payments.order(:id).first.update!(refunded_cents: 300)
      member.recount!

      expect(dashboard["sources"]).to eq([ row("link", "Instagram bio", 2_600, supporters: 2, members: 1, link_id: bio_link.id) ])
    end

    it "still counts a member who has left since, and no one who never paid or got it all back" do
      paid_membership(amounts: [ 700 ], status: "canceled", link: bio_link)
      create_membership(profile, status: "incomplete", link: bio_link)
      refunded = paid_membership(amounts: [ 700 ], link: bio_link)
      refunded.payments.update_all(refunded_cents: 700)
      refunded.recount!

      board = dashboard

      expect(board["sources"]).to eq([ row("link", "Instagram bio", 700, supporters: 1, members: 1, link_id: bio_link.id) ])
      expect(board["earnings"]["members"]).to eq("count" => 1, "paid_cents" => 700, "last_30_days_cents" => 700, "previous_30_days_cents" => 0)
    end

    it "files members by Support's own rules: channel, then link, then UTM tag, then referrer, then direct" do
      campaign = launch_campaign(creator, destination_url: "https://thin.ly/@maria")
      channel = campaign.channels.find_by!(key: "reddit_ads")
      youtube = "https://www.youtube.com/watch?v=1"

      paid_membership(amounts: [ 1_000 ], link: channel.links.first, link_campaign_id: campaign.id, campaign_channel_id: channel.id,
                      utm: { "source" => "reddit" })
      paid_membership(amounts: [ 800 ], link: bio_link, utm: { "source" => "newsletter" }, referrer: youtube)
      create_paid_support(page, amount_cents: 500, utm: { "source" => "newsletter" })
      paid_membership(amounts: [ 600 ], utm: { "source" => "newsletter" }, referrer: youtube)
      paid_membership(amounts: [ 400 ], referrer: youtube)
      paid_membership(amounts: [ 300 ], utm: { "source" => "" })
      create_paid_support(page, amount_cents: 200)

      expect(dashboard["sources"]).to eq([
        row("utm", "newsletter", 1_100, supporters: 2, members: 1),
        row("channel", "Reddit Ads · #{campaign.name}", 1_000, supporters: 1, members: 1, campaign_id: campaign.id),
        row("link", "Instagram bio", 800, supporters: 1, members: 1, link_id: bio_link.id),
        row("direct", "Direct", 500, supporters: 2, members: 1),
        row("referrer", "youtube.com", 400, supporters: 1, members: 1)
      ])
    end

    it "files a member whose campaign or link was deleted since by what is left, as their support would be" do
      campaign = launch_campaign(creator, destination_url: "https://thin.ly/@maria")
      channel = campaign.channels.find_by!(key: "reddit_ads")
      link = channel.links.first
      link.update_columns(title: "Reddit post")
      create_paid_support(page, amount_cents: 1_000, link: link, link_campaign: campaign, campaign_channel: channel)
      paid_membership(amounts: [ 700 ], link: link, link_campaign_id: campaign.id, campaign_channel_id: channel.id)
      old_bio = create(:link, user: creator, title: "Old bio")
      paid_membership(amounts: [ 400 ], link: old_bio, utm: { "source" => "newsletter" })

      campaign.destroy!
      old_bio.destroy!

      expect(dashboard["sources"]).to eq([
        row("link", "Reddit post", 1_700, supporters: 2, members: 1, link_id: link.id),
        row("utm", "newsletter", 400, supporters: 1, members: 1)
      ])
    end
  end

  it "keeps members' money beside the one-time totals, in the same 30-day windows" do
    create_paid_support(page, amount_cents: 2_000)
    member = paid_membership(amounts: [ 700, 700 ])
    member.payments.order(:id).first.update!(paid_at: 45.days.ago)

    earnings = dashboard["earnings"]

    expect(earnings).to include("total_cents" => 2_000, "last_30_days_cents" => 2_000, "previous_30_days_cents" => 0, "supporters_count" => 1)
    expect(earnings["members"]).to eq("count" => 1, "paid_cents" => 1_400, "last_30_days_cents" => 700, "previous_30_days_cents" => 700)
  end

  it "never shows another creator's members" do
    other = make_members_creator(create(:user), handle: "someoneelse")
    paid_membership(on: other, amounts: [ 900 ], link: create(:link, user: other.user, title: "Their bio"))

    board = dashboard

    expect(board["sources"]).to eq([])
    expect(board["earnings"]["members"]).to eq(no_members)
  end

  describe "the MCP get_support_summary tool" do
    let(:key) { ApiKey.generate!(user: creator, name: "agent") }

    def summary
      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "get_support_summary", arguments: {} } }.to_json,
                   headers: { "Authorization" => "Bearer #{key.plaintext}", "Accept" => "application/json, text/event-stream",
                              "CONTENT_TYPE" => "application/json" }
      json["result"]
    end

    it "counts members in the sources and reports their money on its own" do
      create_paid_support(page, amount_cents: 2_500, link: bio_link)
      paid_membership(amounts: [ 500, 500 ], link: bio_link)

      result = summary

      expect(result["isError"]).to be(false)
      expect(result["structuredContent"]["earnings"]).to include("total" => 25.0, "last_30_days" => 25.0, "supporters" => 1)
      expect(result["structuredContent"]["earnings"]["members"]).to eq("count" => 1, "paid" => 10.0, "last_30_days" => 10.0, "previous_30_days" => 0.0)
      expect(result["structuredContent"]["sources"]).to eq([
        { "kind" => "link", "label" => "Instagram bio", "amount" => 35.0, "supporters" => 2, "members" => 1 }
      ])
      expect(result["content"].first["text"]).to include("$25 from 1 supporter and $10 from 1 member. Most came through Instagram bio.")
    end

    it "words the headline as before when there are no members" do
      create_paid_support(page, amount_cents: 2_500, link: bio_link)

      result = summary

      expect(result["structuredContent"]["earnings"]["members"]).to eq("count" => 0, "paid" => 0.0, "last_30_days" => 0.0, "previous_30_days" => 0.0)
      expect(result["content"].first["text"]).to include("$25 from 1 supporter. Most came through Instagram bio.")
    end
  end
end
