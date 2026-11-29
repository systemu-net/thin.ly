require "rails_helper"

RSpec.describe "API keys", type: :request do
  let!(:user) { create(:user) }
  let(:headers) { auth_headers(user) }

  def bearer(token) = { "Authorization" => "Bearer #{token}" }

  describe "managing keys" do
    it "shows the secret once, at creation, and never again" do
      post "/api/v1/api_keys", params: { name: "Claude Code" }, headers: headers, as: :json

      expect(response).to have_http_status(:created)
      token = json["token"]
      expect(token).to match(/\Atly_[A-Za-z0-9]{40}\z/)
      expect(json["api_key"]).to include("name" => "Claude Code", "access" => "full")
      expect(json["api_key"]["hint"]).not_to eq(token)

      get "/api/v1/api_keys", headers: headers

      expect(response.body).not_to include(token)
      expect(json["api_keys"].size).to eq(1)
      expect(json).to include("limit" => 1, "used" => 1)
      expect(json["endpoints"]["mcp"]).to end_with("/mcp")
    end

    it "stops at the plan's limit" do
      ApiKey.generate!(user: user, name: "first")

      post "/api/v1/api_keys", params: { name: "second" }, headers: headers, as: :json

      expect(response).to have_http_status(:too_many_requests)
      expect(json).to include("upgrade" => true)
    end

    it "revokes a key immediately" do
      key = ApiKey.generate!(user: user, name: "leaked")

      delete "/api/v1/api_keys/#{key.id}", headers: headers
      expect(response).to have_http_status(:no_content)

      get "/api/v1/links", headers: bearer(key.plaintext)
      expect(response).to have_http_status(:unauthorized)
    end

    it "cannot be done with an API key — a leaked key must not mint more" do
      key = ApiKey.generate!(user: user, name: "automation")

      post "/api/v1/api_keys", params: { name: "sneaky" }, headers: bearer(key.plaintext), as: :json
      expect(response).to have_http_status(:forbidden)

      get "/api/v1/api_keys", headers: bearer(key.plaintext)
      expect(response).to have_http_status(:forbidden)

      delete "/api/v1/api_keys/#{key.id}", headers: bearer(key.plaintext)
      expect(response).to have_http_status(:forbidden)
      expect(key.reload).not_to be_revoked
    end
  end

  describe "using a key on the existing API" do
    let(:key) { ApiKey.generate!(user: user, name: "automation") }

    before { stub_link_jobs }

    it "acts as its owner" do
      create(:link, user: user, title: "Mine")
      create(:link, user: create(:user), title: "Someone else's")

      get "/api/v1/links", headers: bearer(key.plaintext)

      expect(response).to have_http_status(:ok)
      expect(json["links"].map { |l| l["title"] }).to eq([ "Mine" ])
    end

    it "creates a link" do
      expect {
        post "/api/v1/links", params: { link: { original_url: "https://levelcode.ai/docs" } }, headers: bearer(key.plaintext), as: :json
      }.to change { user.links.count }.by(1)

      expect(response).to have_http_status(:created)
    end

    it "records when it was last used" do
      expect { get "/api/v1/links", headers: bearer(key.plaintext) }.to change { key.reload.last_used_at }.from(nil)
    end

    it "is rejected when wrong, with a clear answer" do
      get "/api/v1/links", headers: bearer("tly_#{'x' * 40}")

      expect(response).to have_http_status(:unauthorized)
      expect(json["error"]).to include("not valid")
      expect(response.headers["WWW-Authenticate"]).to include("Bearer")
    end

    it "read-only keys can read and cannot write" do
      readonly = ApiKey.generate!(user: create(:user), name: "dashboard", access: "read")

      get "/api/v1/links", headers: bearer(readonly.plaintext)
      expect(response).to have_http_status(:ok)

      post "/api/v1/links", params: { link: { original_url: "https://a.example" } }, headers: bearer(readonly.plaintext), as: :json
      expect(response).to have_http_status(:forbidden)
      expect(json["error"]).to include("read-only")
    end

    it "leaves ordinary sign-in tokens alone" do
      get "/api/v1/links", headers: headers
      expect(response).to have_http_status(:ok)

      get "/api/v1/links", headers: bearer("not-a-thinly-key")
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
