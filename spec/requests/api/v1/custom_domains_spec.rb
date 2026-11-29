require "rails_helper"

RSpec.describe "Own domains API", type: :request do
  let(:owner) { paying_customer(plan: "creator") }

  before do
    allow(LinkScannerJob).to receive(:perform_async)
    allow(QrCodeGeneratorJob).to receive(:perform_async)
  end

  # DNS that proves and points `domain`, and an edge that answers over HTTPS.
  def dns_ready_for(domain)
    resolver = instance_double(CustomDomains::Resolver, cname: domain.cname_target, addresses: [ "203.0.113.5" ], txt: [], nameservers: [])
    allow(CustomDomains::Resolver).to receive(:new).and_return(resolver)
    allow(CustomDomains::Https).to receive(:new).and_return(instance_double(CustomDomains::Https, check: [ true, "ok" ]))
  end

  def body = JSON.parse(response.body)

  it "shows Free what the feature is and where it starts, then asks for the upgrade at Add" do
    free = create(:user)
    free.profile.update!(website: "https://www.brandco.com/about")

    get "/api/v1/custom_domains", headers: auth_headers(free)
    expect(body).to include("enabled" => true, "target" => "domains.thin.ly", "suggestion" => "go.brandco.com", "domains" => [])
    expect(body["plan"]).to include("limit" => 0, "first_tier" => "creator")

    post "/api/v1/custom_domains", params: { custom_domain: { hostname: "go.brandco.com" } }, headers: auth_headers(free)
    expect(response).to have_http_status(:too_many_requests)
    expect(body).to include("upgrade" => true, "error" => "Links on your own domain come with the Creator plan.")
  end

  it "adds a domain with the one record to create, and holds the plan's limit" do
    post "/api/v1/custom_domains", params: { custom_domain: { hostname: "https://Go.Brand.com/" } }, headers: auth_headers(owner)

    expect(response).to have_http_status(:created)
    domain = CustomDomain.find(body["domain"]["id"])
    expect(body["domain"]).to include("hostname" => "go.brand.com", "status" => "pending", "default" => true)
    expect(body["domain"]["records"]).to eq([ { "type" => "CNAME", "name" => "go", "value" => "#{domain.token}.domains.thin.ly" } ])

    post "/api/v1/custom_domains", params: { custom_domain: { hostname: "go.other.com" } }, headers: auth_headers(owner)
    expect(response).to have_http_status(:too_many_requests)
  end

  it "explains a name it can't use" do
    post "/api/v1/custom_domains", params: { custom_domain: { hostname: "links.thin.ly" } }, headers: auth_headers(owner)

    expect(response).to have_http_status(:unprocessable_content)
    expect(body["errors"].first).to include("belongs to thin.ly")
  end

  it "checks on demand, goes live, and doesn't hammer DNS when asked twice" do
    domain = owner.custom_domains.create!(hostname: "go.brand.com", default: true)
    dns_ready_for(domain)

    post "/api/v1/custom_domains/#{domain.id}/check", headers: auth_headers(owner)
    expect(body["domain"]).to include("status" => "live")
    expect(body["domain"]["check"]).to include("owned" => true, "pointing" => true, "secure" => true)

    post "/api/v1/custom_domains/#{domain.id}/check", headers: auth_headers(owner)
    expect(CustomDomains::Resolver).to have_received(:new).once
  end

  context "with a live domain" do
    let!(:domain) { owner.custom_domains.create!(hostname: "go.brand.com", status: "live", owned_at: Time.current, default: true) }
    let!(:old_link) { owner.links.create!(original_url: "https://brand.com/old", use_default_domain: false) }

    it "makes new links on it, or on thin.ly when asked, and shows each with its address" do
      post "/api/v1/links", params: { link: { original_url: "https://brand.com/new" } }, headers: auth_headers(owner)
      branded = body["link"]
      expect(branded).to include("domain" => "go.brand.com", "short_url" => "https://go.brand.com/#{branded['lookup_code']}")

      post "/api/v1/links", params: { link: { original_url: "https://brand.com/plain", custom_domain_id: "" } }, headers: auth_headers(owner)
      expect(body["link"]).to include("domain" => nil, "custom_domain_id" => nil)
      expect(body["link"]["short_url"]).to eq(body["link"]["thinly_url"])
    end

    it "refuses another account's domain for a link" do
      rival = paying_customer(plan: "creator")
      rival_domain = rival.custom_domains.create!(hostname: "go.rival.com", status: "live", owned_at: Time.current)

      post "/api/v1/links", params: { link: { original_url: "https://brand.com/x", custom_domain_id: rival_domain.id } }, headers: auth_headers(owner)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "moves a link between thin.ly and the domain from its side panel" do
      patch "/api/v1/links/#{old_link.lookup_code}", params: { link: { custom_domain_id: domain.id } }, headers: auth_headers(owner)
      expect(body["link"]).to include("domain" => "go.brand.com")

      patch "/api/v1/links/#{old_link.lookup_code}", params: { link: { custom_domain_id: "" } }, headers: auth_headers(owner)
      expect(body["link"]).to include("domain" => nil)
    end

    it "shows every link with the domain in one go, and lists them all on it" do
      post "/api/v1/custom_domains/#{domain.id}/apply", headers: auth_headers(owner)
      expect(body["moved"]).to eq(1)

      get "/api/v1/links", headers: auth_headers(owner)
      expect(body["links"].map { |l| l["short_url"] }).to all(start_with("https://go.brand.com/"))
    end

    it "keeps settings in plain web addresses" do
      patch "/api/v1/custom_domains/#{domain.id}", params: { custom_domain: { root_url: "https://brand.com", not_found_url: "nope" } }, headers: auth_headers(owner)
      expect(response).to have_http_status(:unprocessable_content)

      patch "/api/v1/custom_domains/#{domain.id}", params: { custom_domain: { root_url: "https://brand.com" } }, headers: auth_headers(owner)
      expect(body["domain"]).to include("root_url" => "https://brand.com")
    end

    it "removes a domain and puts its links back on thin.ly, still working" do
      branded = owner.links.create!(original_url: "https://brand.com/new")

      delete "/api/v1/custom_domains/#{domain.id}", headers: auth_headers(owner)
      expect(response).to have_http_status(:no_content)
      expect(branded.reload.custom_domain_id).to be_nil
      expect(branded.shortened_url).to eq(branded.thinly_url)
    end

    it "never touches someone else's domain" do
      other = create(:user)
      delete "/api/v1/custom_domains/#{domain.id}", headers: auth_headers(other)
      expect(response).to have_http_status(:not_found)
      expect(domain.reload).to be_persisted
    end
  end
end
