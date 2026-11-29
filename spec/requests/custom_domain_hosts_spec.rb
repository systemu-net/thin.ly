require "rails_helper"

RSpec.describe "Short links on a customer's own domain", type: :request do
  let(:owner) { paying_customer(plan: "creator") }
  let!(:domain) do
    CustomDomain.create!(user: owner, hostname: "go.brand.com", status: "live", owned_at: Time.current, default: true)
  end
  let!(:own_link) { owner.links.create!(original_url: "https://brand.com/spring-menu") }
  let!(:someone_elses) { create(:user).links.create!(original_url: "https://elsewhere.example.com/") }

  before do
    allow(LinkScannerJob).to receive(:perform_async)
    allow(QrCodeGeneratorJob).to receive(:perform_async)
    allow(ClickJob).to receive(:perform_async)
    host! "go.brand.com"
  end

  it "redirects the owner's short links and counts the click" do
    get "/#{own_link.lookup_code}"

    expect(response).to redirect_to("https://brand.com/spring-menu")
    expect(ClickJob).to have_received(:perform_async).with(own_link.lookup_code, anything, anything, anything, anything, anything, anything)
  end

  it "never vouches for another account's link" do
    get "/#{someone_elses.lookup_code}"

    expect(response).to have_http_status(:not_found)
    expect(response.body).to include("This link doesn't go anywhere")
    expect(ClickJob).not_to have_received(:perform_async)
  end

  it "sends the bare domain where the customer chose, else to their thin.ly page" do
    domain.update!(root_url: "https://brand.com")
    get "/"
    expect(response).to redirect_to("https://brand.com")

    domain.update!(root_url: nil)
    create(:profile, user: owner, handle: "brandco") unless owner.profile
    owner.profile.update!(handle: "brandco")
    get "/"
    expect(response.location).to end_with("/@brandco")
  end

  it "answers the HTTPS check for its own name" do
    get "/.well-known/thinly-domain"

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)).to eq("domain" => "go.brand.com", "service" => "thin.ly")
  end

  it "serves nothing else: no API, no sign-in, no app" do
    get "/api/v1/links"
    expect(response).to have_http_status(:not_found)

    post "/users/sign_in", params: { user: { email: owner.email, password: "x" } }
    expect(response).to have_http_status(:not_found)

    domain.update!(not_found_url: "https://brand.com/oops")
    get "/pricing/plans"
    expect(response).to redirect_to("https://brand.com/oops")
  end

  it "sends unsafe links to thin.ly's warning page and dead links to the customer's not-found page" do
    own_link.update_columns(is_safe: false)
    get "/#{own_link.lookup_code}"
    expect(response.location).to end_with("/unsafe-link")
    expect(URI(response.location).host).not_to eq("go.brand.com")

    own_link.update_columns(is_safe: true, state: "paused")
    domain.update!(not_found_url: "https://brand.com/back-soon")
    get "/#{own_link.lookup_code}"
    expect(response).to redirect_to("https://brand.com/back-soon")
  end

  it "keeps every link working on thin.ly, whatever its domain" do
    host! "www.example.com"
    get "/#{own_link.lookup_code}"
    expect(response).to redirect_to("https://brand.com/spring-menu")
  end

  it "doesn't serve a domain that isn't proven yet" do
    pending_domain = CustomDomain.create!(user: owner, hostname: "go.later.com", root_url: "https://later.com")
    host! pending_domain.hostname
    get "/"
    expect(response.location.to_s).not_to eq("https://later.com")
  end

  describe "through the CloudFront edge" do
    # The edge sends Host = the app's origin name. Its viewer-request function
    # copies the customer's name into X-Forwarded-Host, and CloudFront adds the
    # visitor's location headers.
    before { host! "origin.thin.ly" }

    it "serves the domain named in X-Forwarded-Host and keeps the click's country" do
      get "/#{own_link.lookup_code}", headers: { "X-Forwarded-Host" => "go.brand.com", "CloudFront-Viewer-Country" => "DE" }

      expect(response).to redirect_to("https://brand.com/spring-menu")
      expect(ClickJob).to have_received(:perform_async)
        .with(own_link.lookup_code, anything, anything, anything, anything, hash_including("country" => "DE"), anything)
    end

    it "answers the HTTPS check for the forwarded name, and nothing for another account's code" do
      get "/.well-known/thinly-domain", headers: { "X-Forwarded-Host" => "go.brand.com" }
      expect(response.parsed_body).to include("domain" => "go.brand.com", "service" => "thin.ly")

      get "/#{someone_elses.lookup_code}", headers: { "X-Forwarded-Host" => "go.brand.com" }
      expect(response).to have_http_status(:not_found)
    end
  end
end
