require "rails_helper"

# The Supporters goal end to end: a campaign sends people to the creator's
# own page through its tracked links, they support or join there, and the
# campaign page counts each of them as a supporter of the channel that
# brought them. Nothing reaches Stripe.
RSpec.describe "A Supporters campaign, from the click to its campaign page", type: :request do
  include AuthHelpers

  let!(:profile) { make_members_creator(handle: "maria") }
  let(:creator) { profile.user }
  let(:fan) { create(:user, onboarding: "fan") }
  let(:tier) { create_tier(profile, price_cents: 500) }
  let(:browser) { { "User-Agent" => CampaignHelpers::BROWSER_UA } }

  before do
    stub_const("ENV", ENV.to_h.merge("DEV_HOST" => "https://thin.ly", "SUPPORT_APP_HOST" => nil, "PROFILE_HOST" => nil))
    allow(SupportPayments).to receive(:connect_webhook_secret).and_return(SupportPaymentsHelpers::CONNECT_SECRET)
    stub_link_jobs
    stub_membership_stripe
  end

  # Follows a short link as a person would; returns the click id the page got.
  def click_through(link)
    get "/#{link.lookup_code}", headers: browser
    expect(response.headers["Location"]).to start_with("https://thin.ly/@maria?")
    URI.decode_www_form(URI.parse(response.headers["Location"]).query).to_h.fetch("tly_cid")
  end

  it "counts a support and a new member as two supporters of the channel that brought them" do
    post "/api/v1/campaigns/launch", params: { brief: { goal: "supporters", budget: 300, destination_url: "thin.ly/@maria" } },
                                     headers: auth_headers(creator), as: :json
    expect(response).to have_http_status(:created)
    campaign = LinkCampaign.find(json["campaign"]["id"])
    link = campaign.channels.find_by!(key: "meta_ads").links.first

    # A support, paid on the page.
    post "/api/v1/profiles/maria/support", params: { quantity: 3, cid: click_through(link) }, as: :json
    support = Support.last
    support.mark_paid!(stripe_session_for(support))

    # A member, who joins from the same channel and pays the first month.
    post "/api/v1/profiles/maria/memberships", params: { tier_id: tier.id, cid: click_through(link) },
                                               headers: auth_headers(fan), as: :json
    membership = Membership.last
    expect(membership.link).to eq(link)
    post_connect_event("checkout.session.completed", {
      id: membership.stripe_checkout_session_id, object: "checkout.session", mode: "subscription", status: "complete",
      payment_status: "paid", subscription: "sub_e2e", customer: "cus_e2e",
      metadata: { kind: "membership", membership_id: membership.id.to_s }
    }, account: account_of(profile))
    post_connect_event("invoice.paid", invoice_payload(membership.reload, id: "in_e2e", amount_paid: 500), account: account_of(profile))

    get "/api/v1/campaigns/#{campaign.id}/report", headers: auth_headers(creator)
    expect(json["campaign"]).to include("goal_label" => "Supporters", "conversion_label" => "supporters")
    expect(json["channels"].find { |c| c["key"] == "meta_ads" }).to include("conversions" => 2, "conversion_value_cents" => support.amount_cents + 500)
    expect(json["totals"]).to include("conversions" => 2)
    expect(json["goal_progress"]["secondary"]).to include("label" => "Supporters", "current" => 2)
    expect(json["tracking"]).to include("automatic" => true)
    expect(json["insights"].map { |i| i["key"] }).not_to include("support_off", "install_tracking")

    get "/api/v1/campaigns", headers: auth_headers(creator)
    expect(json["campaigns"].find { |c| c["id"] == campaign.id }["card"]).to include("conversions" => 2)
  end
end
