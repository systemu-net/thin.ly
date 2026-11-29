require "rails_helper"

RSpec.describe CampaignCatalog do
  it "counts a Supporters campaign in exactly the conversions thin.ly writes for supports and memberships" do
    expect(described_class.conversion_events("supporters")).to contain_exactly(Support::CONVERSION_EVENT, Membership::CONVERSION_EVENT)
    expect(described_class.conversion_events("signups")).to be_nil
  end

  it "offers Supporters first, sent to the customer's own page, while support payments are on" do
    allow(SupportPayments).to receive(:enabled?).and_return(true)
    goals = described_class.as_json[:goals]

    expect(goals.first).to include(key: "supporters", label: "Supporters", metric_label: "supporters", destination: "own_page")
    expect(goals.find { |g| g[:key] == "signups" }).not_to have_key(:destination)

    allow(SupportPayments).to receive(:enabled?).and_return(false)
    expect(described_class.as_json[:goals].map { |g| g[:key] }).to eq(%w[awareness traffic leads signups sales event launch])
    expect(described_class.available?("supporters")).to be(false)
    expect(described_class.available?("nonsense")).to be(false)
  end
end
