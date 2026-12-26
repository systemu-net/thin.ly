require "rails_helper"

# rubocop:disable Metrics/BlockLength
RSpec.describe StripeSplit::Checkouts do
  let(:source) { { api_key: "sk_test_levelcode" } }
  let(:out) { StringIO.new }
  let(:events) { [] }

  def list(*objects)
    Stripe::ListObject.construct_from(object: "list", data: objects, has_more: false, url: "/v1/x")
  end

  def open_session(id)
    Stripe::Checkout::Session.construct_from(id: id, object: "checkout.session", status: "open", customer: "cus_1")
  end

  def completion(id, type: "checkout.session.completed", pending: 1)
    Stripe::Event.construct_from(id: id, object: "event", type: type, created: 1.hour.ago.to_i, pending_webhooks: pending)
  end

  def close(apply: true) = described_class.close(apply: apply, out: out)

  before do
    ENV["STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = "sk_test_thinly"
    allow(Stripe::Account).to receive(:retrieve) do |_id, opts|
      Stripe::Account.construct_from(id: opts == source ? "acct_levelcode" : "acct_thinly")
    end
    ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    ENV["THINLY_BILLING_FROZEN"] = "true"
    allow(Stripe::Checkout::Session).to receive(:list)
      .and_return(list(open_session("cs_thinly"), open_session("cs_levelcode")))
    allow(Stripe::Checkout::Session).to receive(:list_line_items) do |id, _params, _opts|
      list(Stripe::StripeObject.construct_from(id: "li_1", price: { lookup_key: id == "cs_levelcode" ? "orbits_pro" : "creator" }))
    end
    allow(Stripe::Checkout::Session).to receive(:expire)
    allow(Stripe::Event).to receive(:list) { list(*events) }
  end

  it "expires thin.ly's open checkouts and leaves LevelCode's open" do
    expect(close).to be(true)

    expect(Stripe::Checkout::Session).to have_received(:expire).with("cs_thinly", {}, source)
    expect(Stripe::Checkout::Session).not_to have_received(:expire).with("cs_levelcode", anything, anything)
  end

  it "only lists them in a dry run, and doesn't pass while one is open" do
    expect(close(apply: false)).to be(false)

    expect(Stripe::Checkout::Session).not_to have_received(:expire)
    expect(out.string).to include("would expire: cs_thinly")
  end

  it "leaves the entire batch alone if any checkout is unrecognized" do
    allow(Stripe::Checkout::Session).to receive(:list_line_items).with("cs_levelcode", anything, source)
      .and_return(list(Stripe::StripeObject.construct_from(price: { lookup_key: "other_product" })))
    expect { close }.to raise_error(StripeSplit::Error, /cs_levelcode/)
    expect(Stripe::Checkout::Session).not_to have_received(:expire)
  end

  it "holds the cutover while a completed checkout hasn't reached the app" do
    events.push(completion("evt_waiting"), completion("evt_arrived"))
    ProcessedStripeEvent.mark_as_processed!("evt_arrived", "checkout.session.completed")

    expect(close).to be(false)

    expect(out.string).to include("not received yet: checkout.session.completed evt_waiting", "resend")
    expect(out.string).not_to include("evt_arrived")
  end

  it "doesn't wait for a delayed-payment event no endpoint is waiting for" do
    events.push(completion("evt_async", type: "checkout.session.async_payment_succeeded", pending: 0))
    expect(close).to be(true)
  end

  it "won't expire anything before thin.ly's billing is frozen, since new checkouts would keep opening" do
    ENV.delete("THINLY_BILLING_FROZEN")

    expect { close }.to raise_error(StripeSplit::Error, /Freeze thin.ly's billing first/)
    expect(Stripe::Checkout::Session).not_to have_received(:expire)
  end

  it "won't run after the split, when LevelCode's handler claims these events" do
    ENV["STRIPE_SPLIT"] = "true"
    expect { close }.to raise_error(StripeSplit::Error, /before turning STRIPE_SPLIT on/)
  end

  it "does not expire open sessions if the staged key is missing" do
    ENV.delete("THINLY_NEXT_STRIPE_SECRET_KEY")
    expect { close }.to raise_error(StripeSplit::Error, /THINLY_NEXT/)
    expect(Stripe::Checkout::Session).not_to have_received(:expire)
  end
end
# rubocop:enable Metrics/BlockLength
