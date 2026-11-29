require "rails_helper"

# CREATOR_PAGES.md phase 3, "done when": every lifecycle event changes access
# correctly, and replaying any event changes nothing. Events arrive signed on
# the Connect webhook, as Stripe sends them (API version 2026-01-28.clover).
RSpec.describe "Membership lifecycle (Connect webhook)", type: :request do
  include AuthHelpers

  let(:profile) { make_members_creator }
  let(:account) { account_of(profile) }
  let(:tier) { create_tier(profile) }
  let(:fan) { create(:user, onboarding: "fan") }
  let(:membership) do
    create_membership(profile, member: fan, tier: tier, status: "incomplete", stripe_subscription_id: nil, stripe_customer_id: nil,
                               stripe_checkout_session_id: "cs_test_1")
  end
  let(:post_record) { publish_post(profile, audience: "members") }

  before do
    allow(SupportPayments).to receive(:connect_webhook_secret).and_return(SupportPaymentsHelpers::CONNECT_SECRET)
    ActionMailer::Base.deliveries.clear
  end

  def access? = PostAccess.new(profile, fan).can_see?(post_record)

  def complete_checkout(id: "evt_checkout")
    post_connect_event("checkout.session.completed", {
      id: "cs_test_1", object: "checkout.session", mode: "subscription", status: "complete", payment_status: "paid",
      subscription: "sub_123", customer: "cus_123", metadata: { kind: "membership", membership_id: membership.id.to_s }
    }, account: account, id: id)
    membership.reload
  end

  it "opens members-only posts when the first payment goes through, once" do
    expect(access?).to be(false)

    complete_checkout
    expect(membership).to have_attributes(status: "active", stripe_subscription_id: "sub_123", stripe_customer_id: "cus_123")
    expect(access?).to be(true)
    expect(Notification.where(kind: "member.joined", recipient: profile.user).count).to eq(1)

    complete_checkout(id: "evt_checkout_again")
    expect(Notification.where(kind: "member.joined").count).to eq(1)
  end

  it "follows the subscription: past due keeps access, cancelled ends it" do
    complete_checkout

    post_connect_event("customer.subscription.updated", subscription_payload(membership, status: "past_due"), account: account)
    expect(membership.reload.status).to eq("past_due")
    expect(access?).to be(true)

    post_connect_event("customer.subscription.updated", subscription_payload(membership, cancel_at_period_end: true, period_end: 9.days.from_now), account: account)
    expect(membership.reload).to have_attributes(status: "active", cancel_at_period_end: true)
    expect(membership.current_period_end).to be_within(2.seconds).of(9.days.from_now)

    post_connect_event("customer.subscription.deleted", subscription_payload(membership, status: "canceled"), account: account)
    expect(membership.reload).to have_attributes(status: "canceled")
    expect(membership.ended_at).to be_present
    expect(access?).to be(false)
  end

  it "counts each paid invoice once, whatever the number of deliveries, and subtracts refunds" do
    complete_checkout
    invoice = invoice_payload(membership, id: "in_1", amount_paid: 500, fee: 25)

    2.times { post_connect_event("invoice.paid", invoice, account: account) }
    post_connect_event("invoice.payment_succeeded", invoice, account: account)
    expect(membership.reload.total_paid_cents).to eq(500)
    expect(membership.payments.sole).to have_attributes(fee_cents: 25, currency: "USD")

    post_connect_event("invoice_payment.paid", { id: "inpay_1", object: "invoice_payment", invoice: "in_1",
                                                 payment: { type: "payment_intent", payment_intent: "pi_1" } }, account: account)
    post_connect_event("charge.refunded", { id: "ch_1", object: "charge", payment_intent: "pi_1", amount_refunded: 200 }, account: account)
    expect(membership.reload.total_paid_cents).to eq(300)

    post_connect_event("invoice.paid", invoice_payload(membership, id: "in_2", amount_paid: 500), account: account)
    expect(membership.reload.total_paid_cents).to eq(800)
  end

  # Like a support, a member who came through a short link is credited to it:
  # one conversion per membership, which link, channel and campaign reports
  # count (a Supporters campaign counts it as a supporter).
  describe "credit to the link that brought the member" do
    let(:link) { create(:link, user: profile.user, original_url: "https://thin.ly/@maria", title: "Instagram bio") }
    let(:click) { Click.create!(link: link, is_bot: false, ip_address: "203.0.113.7", uid: "memberclick0001") }

    before { membership.update!(click: click, link: link) }

    def refund_first_invoice(amount)
      post_connect_event("invoice_payment.paid", { id: "inpay_1", object: "invoice_payment", invoice: "in_1",
                                                   payment: { type: "payment_intent", payment_intent: "pi_1" } }, account: account)
      post_connect_event("charge.refunded", { id: "ch_1", object: "charge", payment_intent: "pi_1", amount_refunded: amount }, account: account)
    end

    it "records one conversion with the first payment, once, and keeps its value to what was paid" do
      complete_checkout
      expect(Conversion.count).to eq(0) # joined, but nothing paid yet

      first = invoice_payload(membership, id: "in_1", amount_paid: 500)
      2.times { post_connect_event("invoice.paid", first, account: account) }
      post_connect_event("invoice.payment_succeeded", first, account: account)
      expect(Conversion.sole).to have_attributes(
        link_id: link.id, click_id: click.id, event_name: "membership", source: "membership",
        value_cents: 500, currency: "USD", external_id: "membership-#{membership.id}"
      )

      post_connect_event("invoice.paid", invoice_payload(membership, id: "in_2", amount_paid: 500), account: account)
      expect(Conversion.sole.value_cents).to eq(1_000)

      refund_first_invoice(200)
      expect(Conversion.sole.value_cents).to eq(800)
    end

    it "withdraws it when everything the member paid is refunded" do
      complete_checkout
      post_connect_event("invoice.paid", invoice_payload(membership, id: "in_1", amount_paid: 500), account: account)
      expect(Conversion.count).to eq(1)

      refund_first_invoice(500)
      expect(Conversion.count).to eq(0)
    end

    it "never changes a conversion someone else reported" do
      Conversion.record_for_click!(click, event_name: "membership", value_cents: 1, source: "pixel")
      complete_checkout
      post_connect_event("invoice.paid", invoice_payload(membership, id: "in_1", amount_paid: 500), account: account)
      refund_first_invoice(500)

      expect(Conversion.where(source: "pixel").sole.value_cents).to eq(1)
    end

    it "credits nobody when the member didn't come through a link" do
      membership.update!(click: nil, link: nil)
      complete_checkout
      post_connect_event("invoice.paid", invoice_payload(membership, id: "in_1", amount_paid: 500), account: account)

      expect(membership.reload.total_paid_cents).to eq(500)
      expect(Conversion.count).to eq(0)
    end
  end

  it "brings a past-due membership back when the retried invoice is paid" do
    complete_checkout
    post_connect_event("invoice.payment_failed", invoice_payload(membership), account: account)
    expect(membership.reload.status).to eq("past_due")

    post_connect_event("invoice.paid", invoice_payload(membership), account: account)
    expect(membership.reload.status).to eq("active")
  end

  it "changes nothing when the exact same event is delivered again" do
    complete_checkout
    event_id = post_connect_event("customer.subscription.deleted", subscription_payload(membership, status: "canceled"), account: account)
    ended = membership.reload.ended_at

    travel 1.hour do
      post_connect_event("customer.subscription.deleted", subscription_payload(membership, status: "canceled"), account: account, id: event_id)
      expect(response).to have_http_status(:ok)
    end
    expect(membership.reload.ended_at).to eq(ended)
  end

  it "ignores the same events from any other connected account" do
    other = "acct_someone_else"
    post_connect_event("checkout.session.completed", {
      id: "cs_test_1", object: "checkout.session", mode: "subscription", payment_status: "paid",
      subscription: "sub_x", customer: "cus_x", metadata: { kind: "membership", membership_id: membership.id.to_s }
    }, account: other)

    expect(membership.reload.status).to eq("incomplete")
  end

  it "closes an abandoned checkout" do
    post_connect_event("checkout.session.expired", { id: "cs_test_1", object: "checkout.session", mode: "subscription",
                                                     metadata: { kind: "membership", membership_id: membership.id.to_s } }, account: account)

    expect(membership.reload.status).to eq("canceled")
  end

  it "welcomes the member with the tier's note and tells the creator" do
    tier.update!(welcome_note: "Thanks for joining! Here's the plan.")

    perform_enqueued_jobs { complete_checkout }

    mails = ActionMailer::Base.deliveries
    welcome = mails.find { |mail| mail.to == [ fan.email ] }
    expect(welcome.subject).to include("Welcome to Inner circle")
    expect(welcome.text_part.body.to_s).to include("Thanks for joining! Here's the plan.")
    expect(mails.find { |mail| mail.to == [ profile.user.email ] }.subject).to include("joined Inner circle")
  end

  it "words a monthly supporter's welcome and notice without a tier name" do
    membership.update!(tier: nil, kind: "monthly", amount_cents: 700)

    perform_enqueued_jobs { complete_checkout }

    mails = ActionMailer::Base.deliveries
    expect(mails.find { |mail| mail.to == [ fan.email ] }.subject).to start_with("Thank you for supporting")
    expect(mails.find { |mail| mail.to == [ profile.user.email ] }.subject).to include("now supports you every month — $7/month")
    get "/api/v1/notifications", headers: auth_headers(profile.user)
    expect(response.body).to include("now supports you every month ($7/month)")
    expect(response.body).not_to include("Monthly supporter")
  end
end

# The hard guard (CREATOR_PAGES.md §10): a thin.ly plan never changes because
# of a member's payment.
RSpec.describe "The plan webhook and connected-account events", type: :request do
  it "ignores any event that carries an account, and leaves its id unclaimed for the Connect webhook" do
    user = create(:user, stripe_id: "cus_plan")
    subscription = user.subscriptions.first!
    subscription.update_columns(subscription_id: "sub_shared", status: "active")
    plan_before = subscription.plan.attributes.slice("name", "links", "qr_codes")
    event = Stripe::Event.construct_from(
      id: "evt_connect_1", type: "customer.subscription.deleted", account: "acct_creator",
      data: { object: { id: "sub_shared", object: "subscription", status: "canceled", customer: "cus_plan", items: { data: [] } } }
    )
    allow(Stripe::Webhook).to receive(:construct_event).and_return(event)

    post "/api/v1/webhooks", params: "{}", headers: { "Content-Type" => "application/json", "Stripe-Signature" => "t=1,v1=x" }

    expect(response).to have_http_status(:ok)
    expect(subscription.reload.status).to eq("active")
    expect(subscription.plan.reload.attributes.slice("name", "links", "qr_codes")).to eq(plan_before)
    expect(ProcessedStripeEvent.where(stripe_event_id: "evt_connect_1")).to be_empty
  end
end
