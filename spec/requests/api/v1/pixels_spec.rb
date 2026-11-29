require "rails_helper"

RSpec.describe "Pixel manager API", type: :request do
  let!(:user) { create(:user) }
  let(:headers) { auth_headers(user) }

  it "lists saved pixels with the providers and consent options to choose from" do
    pixel = user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456", name: "Main")
    campaign = user.link_campaigns.create!(name: "C")
    campaign.pixel_attachments.create!(tracking_pixel: pixel)

    get "/api/v1/pixels", headers: headers

    expect(response).to have_http_status(:ok)
    expect(json["pixels"].first).to include("provider_name" => "Meta Pixel", "attached_to" => 1, "consent_mode" => "skip_regulated")
    expect(json["providers"].map { |p| p["key"] }).to include("meta", "google_ads", "linkedin", "tiktok", "x")
    expect(json["consent_modes"].map { |m| m["key"] }).to eq(%w[skip_regulated ask always])
    expect(json).to include("limit" => 1, "used" => 1)
  end

  it "saves a pixel" do
    post "/api/v1/pixels", params: { provider: "linkedin", pixel_id: "1234567", name: "B2B" }, headers: headers, as: :json

    expect(response).to have_http_status(:created)
    expect(user.tracking_pixels.first).to have_attributes(provider: "linkedin", pixel_id: "1234567", active: true)
  end

  it "explains an id that is in the wrong format" do
    post "/api/v1/pixels", params: { provider: "google_ads", pixel_id: "123456789" }, headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(json["errors"].first).to include("AW-123456789")
  end

  it "stops at the plan's limit" do
    user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")

    post "/api/v1/pixels", params: { provider: "linkedin", pixel_id: "1234567" }, headers: headers, as: :json

    expect(response).to have_http_status(:too_many_requests)
    expect(json).to include("upgrade" => true)
  end

  it "changes the consent mode and pauses a pixel, but never its identity" do
    pixel = user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")

    patch "/api/v1/pixels/#{pixel.id}", params: { consent_mode: "ask", active: false, pixel_id: "9999999999999999", provider: "x" }, headers: headers, as: :json

    expect(pixel.reload).to have_attributes(consent_mode: "ask", active: false, pixel_id: "1234567890123456", provider: "meta")
  end

  it "deletes a pixel and detaches it everywhere" do
    pixel = user.tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")
    user.link_campaigns.create!(name: "C").pixel_attachments.create!(tracking_pixel: pixel)

    delete "/api/v1/pixels/#{pixel.id}", headers: headers

    expect(response).to have_http_status(:no_content)
    expect(PixelAttachment.count).to eq(0)
  end

  it "cannot touch someone else's pixel" do
    other = create(:user).tracking_pixels.create!(provider: "meta", pixel_id: "1234567890123456")

    patch "/api/v1/pixels/#{other.id}", params: { active: false }, headers: headers, as: :json
    expect(response).to have_http_status(:not_found)
  end
end
