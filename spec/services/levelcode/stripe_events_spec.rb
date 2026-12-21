require "rails_helper"

RSpec.describe Levelcode::StripeEvents do
  let(:event) { double("Stripe::Event", id: "evt_#{SecureRandom.hex(4)}", type: "customer.subscription.updated", account: nil) }

  def claimed? = ProcessedStripeEvent.exists?(stripe_event_id: event.id)

  it "claims the event and syncs the wallet" do
    allow(Levelcode::WebhookSync).to receive(:call)

    expect(described_class.process(event)).to eq(:ok)
    expect(Levelcode::WebhookSync).to have_received(:call).with(event)
    expect(claimed?).to be(true)
  end

  it "answers a duplicate without syncing again" do
    ProcessedStripeEvent.mark_as_processed!(event.id, event.type)
    expect(Levelcode::WebhookSync).not_to receive(:call)

    expect(described_class.process(event)).to eq(:ok)
  end

  it "leaves no claim behind when the process stops part way, so Stripe's retry runs the sync" do
    allow(Levelcode::WebhookSync).to receive(:call).and_raise(Interrupt)

    expect { described_class.process(event) }.to raise_error(Interrupt)
    expect(claimed?).to be(false)
  end

  it "asks for a retry when the sync's own write conflicts, rather than calling it a duplicate" do
    allow(Levelcode::WebhookSync).to receive(:call).and_raise(ActiveRecord::RecordNotUnique, "wallet already exists")

    expect(described_class.process(event)).to eq(:retry)
    expect(claimed?).to be(false)
  end

  it "leaves events from a connected account alone" do
    allow(event).to receive(:account).and_return("acct_creator")
    expect(Levelcode::WebhookSync).not_to receive(:call)

    expect(described_class.process(event)).to eq(:ok)
    expect(claimed?).to be(false)
  end
end
