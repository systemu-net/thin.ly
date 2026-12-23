require "rails_helper"

RSpec.describe "Retired landing pages", type: :request do
  let(:owner) { create(:user) }
  let(:draft) { create(:brand_page, :with_published_version, user: owner) }
  let(:published) { draft.published_version }

  it "sends old builder bookmarks to Home, without forwarding editor parameters" do
    host! "thin.ly"
    %w[/pages /pages/create /pages/2i0rpt?edit=1 /pages-mockup /pages-mockup/edit].each do |path|
      get path
      expect(response).to have_http_status(:found)
      expect(response).to redirect_to("/")
    end
  end

  it "leaves the LevelCode app's routing alone" do
    host! "levelcode.ai"
    get "/pages/create"
    expect(response).to redirect_to("/ai/pages/create")
  end

  it "returns 404 even to the owner, without changing stored pages or tracking views" do
    base = "/api/v1/brand_pages"
    editor = "#{base}/#{draft.lookup_code}"
    headers = auth_headers(owner)
    paths = {
      get: [ base, editor, "#{base}/analytics", "#{editor}/resources",
             "/api/v1/page_views", "/api/v1/page_views/by_brand_page" ],
      post: [ base, "#{base}/generate", "#{base}/preview", "#{editor}/publish",
              "#{base}/#{published.lookup_code}/unpublish", "#{editor}/resources", "/api/v1/track/view" ],
      patch: [ editor, "#{editor}/resources/reorder" ],
      delete: [ editor, "#{editor}/resources/1" ]
    }

    paths.each do |verb, urls|
      urls.each do |url|
        public_send(verb, url, headers: headers, as: :json)
        expect(response.status).to eq(404), "#{verb} #{url} returned #{response.status}"
      end
    end

    expect(draft.reload.published_version).to eq(published)
    expect(published.page_views).to be_empty
  end

  it "drains old publisher jobs without republishing or deleting content" do
    code = published.lookup_code
    expect {
      PublishJob.new.perform(code)
      UnpublishJob.new.perform(code)
    }.not_to change { published.reload.attributes }
  end

  it "still cleans up historical drafts, published copies and analytics on account deletion" do
    view = create(:page_view, brand_page: published)
    resource = create(:resource, page: draft, linkable: create(:link, user: owner))
    ids = [ draft.id, published.id ]

    owner.destroy!

    expect(BrandPage.where(id: ids)).to be_empty
    expect(PageView.exists?(view.id)).to be(false)
    expect(Resource.exists?(resource.id)).to be(false)
  end
end
