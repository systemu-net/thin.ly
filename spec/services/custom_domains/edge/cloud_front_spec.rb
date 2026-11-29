require "rails_helper"

# The AWS client here is the real SDK with stubbed answers: every request is
# still validated against CloudFront's API model, so a wrong parameter fails.
RSpec.describe CustomDomains::Edge::CloudFront do
  let(:client) { Aws::CloudFront::Client.new(region: "us-east-1", stub_responses: true) }
  let(:edge) { described_class.new(client: client, distribution_id: "EDIST", connection_group_id: "cg_1") }
  let(:now) { Time.zone.parse("2026-11-27 10:00") }
  let(:domain) { CustomDomain.create!(user: create(:user), hostname: "go.brand.com") }
  let(:certificate_request) { { validation_token_host: "cloudfront" } }

  def tenant(enabled: true)
    {
      distribution_tenant: {
        id: "dt_1", distribution_id: "EDIST", name: "thinly-#{domain.token}", connection_group_id: "cg_1",
        enabled: enabled, domains: [ { domain: "go.brand.com", status: "inactive" } ]
      },
      etag: "ETAG1"
    }
  end

  def certificate(status) = { managed_certificate_details: { certificate_status: status } }
  def calls = client.api_requests.map { |request| request[:operation_name] }
  def params_of(operation) = client.api_requests.reverse.find { |request| request[:operation_name] == operation }[:params]

  it "gives a newly proven domain its own tenant with a managed certificate" do
    client.stub_responses(:get_distribution_tenant, "EntityNotFound")
    client.stub_responses(:create_distribution_tenant, tenant)
    client.stub_responses(:get_managed_certificate_details, "EntityNotFound")

    expect(edge.prepare(domain, now: now)).to have_attributes(state: :issuing, certificate: nil)
    expect(params_of(:create_distribution_tenant)).to eq(
      distribution_id: "EDIST", name: "thinly-#{domain.token}", domains: [ { domain: "go.brand.com" } ],
      connection_group_id: "cg_1", managed_certificate_request: certificate_request, enabled: true
    )
    expect(domain).to have_attributes(edge_id: "dt_1", edge_requests: 1, edge_requested_at: now)
  end

  it "adopts the tenant an earlier check made instead of making a second one" do
    client.stub_responses(:get_distribution_tenant, tenant)
    client.stub_responses(:get_managed_certificate_details, certificate("pending-validation"))

    expect(edge.prepare(domain, now: now)).to have_attributes(state: :issuing, certificate: "pending-validation")
    expect(params_of(:get_distribution_tenant)).to eq(identifier: "thinly-#{domain.token}")
    expect(calls).not_to include(:create_distribution_tenant)
    expect(domain.edge_id).to eq("dt_1")
  end

  it "is ready once the certificate is issued, and finds the tenant by id from then on" do
    domain.update!(edge_id: "dt_1")
    client.stub_responses(:get_distribution_tenant, tenant)
    client.stub_responses(:get_managed_certificate_details, certificate("issued"))

    expect(edge.prepare(domain, now: now)).to have_attributes(state: :ready, certificate: "issued")
    expect(params_of(:get_distribution_tenant)).to eq(identifier: "dt_1")
    expect(params_of(:get_managed_certificate_details)).to eq(identifier: "dt_1")
  end

  it "asks again for a certificate that timed out, keeping the tenant as it is, then backs off and stops" do
    domain.update!(edge_id: "dt_1", edge_requests: 1, edge_requested_at: now - 20.minutes)
    client.stub_responses(:get_distribution_tenant, tenant)
    client.stub_responses(:get_managed_certificate_details, certificate("validation-timed-out"))
    client.stub_responses(:update_distribution_tenant, tenant)

    expect(edge.prepare(domain, now: now)).to have_attributes(state: :issuing, certificate: "validation-timed-out")
    expect(params_of(:update_distribution_tenant)).to eq(
      id: "dt_1", if_match: "ETAG1", distribution_id: "EDIST", connection_group_id: "cg_1",
      domains: [ { domain: "go.brand.com" } ], enabled: true, managed_certificate_request: certificate_request
    )
    expect(domain).to have_attributes(edge_requests: 2, edge_requested_at: now)

    # The third request waits an hour after the second, and the fifth is the last.
    expect(edge.prepare(domain, now: now + 30.minutes)).to have_attributes(state: :failed)
    domain.edge_requests = 5
    expect(edge.prepare(domain, now: now + 30.days)).to have_attributes(state: :failed)
    expect(calls.count(:update_distribution_tenant)).to eq(1)
  end

  it "says when the name is still attached to another CloudFront setup" do
    client.stub_responses(:get_distribution_tenant, "EntityNotFound")
    client.stub_responses(:create_distribution_tenant, "CNAMEAlreadyExists")

    expect(edge.prepare(domain, now: now)).to have_attributes(state: :elsewhere)
    expect(domain).to have_attributes(edge_id: nil, edge_requests: 0)
  end

  it "turns AWS trouble into a status the next check retries, never an exception" do
    client.stub_responses(:get_distribution_tenant, "AccessDenied")
    expect(edge.prepare(domain, now: now)).to have_attributes(state: :error, detail: a_string_including("AccessDenied"))

    client.stub_responses(:get_distribution_tenant, Seahorse::Client::NetworkingError.new(Errno::ECONNRESET.new))
    expect(edge.prepare(domain, now: now)).to have_attributes(state: :error)
  end

  it "names Amazon's issuers for the CAA check" do
    expect(edge.certificate_authorities).to include("amazon.com", "amazontrust.com", "awstrust.com", "amazonaws.com")
  end

  describe "#release" do
    it "disables the tenant first, then deletes it on a later call" do
      client.stub_responses(:get_distribution_tenant, tenant(enabled: true), tenant(enabled: false))
      client.stub_responses(:update_distribution_tenant, tenant(enabled: false))

      expect(edge.release("dt_1")).to eq(:pending)
      expect(params_of(:update_distribution_tenant)).to include(id: "dt_1", if_match: "ETAG1", enabled: false)
      expect(calls).not_to include(:delete_distribution_tenant)

      expect(edge.release("dt_1")).to eq(:done)
      expect(params_of(:delete_distribution_tenant)).to eq(id: "dt_1", if_match: "ETAG1")
    end

    it "is done when the tenant is already gone, and waits while CloudFront catches up" do
      client.stub_responses(:get_distribution_tenant, "EntityNotFound")
      expect(edge.release("dt_1")).to eq(:done)

      client.stub_responses(:get_distribution_tenant, tenant(enabled: false))
      client.stub_responses(:delete_distribution_tenant, "ResourceNotDisabled")
      expect(edge.release("dt_1")).to eq(:pending)
    end
  end

  describe "CustomDomains::Edge.current" do
    it "is CloudFront once a distribution is configured, else the unmanaged edge" do
      expect(CustomDomains::Edge.current).to be_a(CustomDomains::Edge::Unmanaged)

      allow(described_class).to receive(:client).and_return(client)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("CUSTOM_DOMAIN_DISTRIBUTION_ID").and_return("EDIST")
      expect(CustomDomains::Edge.current).to be_a(described_class)
    end
  end
end
