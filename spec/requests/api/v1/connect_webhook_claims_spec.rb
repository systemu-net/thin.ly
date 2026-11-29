require "rails_helper"

# The Connect webhook claims an event in the same transaction as everything its
# handler writes, so an event can never be marked handled without having been.
RSpec.describe "Connect webhook claims", type: :request do
  let(:object) { { id: "cs_test_1", object: "checkout.session" } }

  before do
    allow(SupportPayments).to receive(:connect_webhook_secret).and_return(SupportPaymentsHelpers::CONNECT_SECRET)
  end

  it "keeps no claim when the handler fails, so Stripe's next delivery handles it" do
    allow(SupportPayments::WebhookHandler).to receive(:call) do |event|
      Notification.create!(recipient: create(:user), kind: "support.received", data: {}) # a write that must roll back too
      raise ActiveRecord::ConnectionTimeoutError, "database busy"
    end

    id = nil
    expect { id = post_connect_event("checkout.session.completed", object, account: "acct_1") }
      .not_to change(Notification, :count)
    expect(response).to have_http_status(:internal_server_error)
    expect(ProcessedStripeEvent.exists?(stripe_event_id: id)).to be(false)
  end

  it "treats the handler's own invalid record as a failure to retry, not as a duplicate" do
    allow(SupportPayments::WebhookHandler).to receive(:call).and_raise(ActiveRecord::RecordInvalid.new(User.new))

    post_connect_event("checkout.session.completed", object, account: "acct_1")
    expect(response).to have_http_status(:internal_server_error)
  end

  it "keeps the claim with what the handler wrote" do
    allow(SupportPayments::WebhookHandler).to receive(:call)

    id = post_connect_event("checkout.session.completed", object, account: "acct_1")
    expect(response).to have_http_status(:ok)
    expect(ProcessedStripeEvent.exists?(stripe_event_id: id)).to be(true)
  end

  it "answers a repeat delivery without handling it again" do
    allow(SupportPayments::WebhookHandler).to receive(:call)
    ProcessedStripeEvent.mark_as_processed!("evt_seen", "checkout.session.completed")

    post_connect_event("checkout.session.completed", object, account: "acct_1", id: "evt_seen")

    expect(response).to have_http_status(:ok)
    expect(SupportPayments::WebhookHandler).not_to have_received(:call)
  end
end
