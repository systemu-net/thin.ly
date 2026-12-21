require "rails_helper"

# CREATOR_PAGES.md phase 1, "done when": a shared /@handle link previews the
# creator — fetched here the way iMessage, WhatsApp, X, LinkedIn and Slack do.
RSpec.describe "Link previews for creator pages", type: :request do
  CRAWLERS = {
    "facebook (WhatsApp, Instagram)" => "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)",
    "X" => "Twitterbot/1.0",
    "LinkedIn" => "LinkedInBot/1.0 (compatible; Mozilla/5.0; Apache-HttpClient +http://www.linkedin.com)",
    "Slack" => "Slackbot-LinkExpanding 1.0 (+https://api.slack.com/robots)",
    "iMessage" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4 facebookexternalhit/1.1 Facebot Twitterbot/1.0"
  }.freeze

  let(:creator) { create(:user) }

  before do
    creator.profile.update!(handle: "maria", display_name: "Maria Lopez", bio: "Pet portraits in watercolour.")
  end

  def head_of(path, agent)
    get path, headers: { "User-Agent" => agent, "Accept" => "text/html" }
    response.body[%r{<head>.*</head>}m].to_s
  end

  def meta(head, attribute, key)
    head[/<meta #{attribute}="#{Regexp.escape(key)}" content="([^"]*)"/, 1]
  end

  CRAWLERS.each do |name, agent|
    it "shows #{name} the creator's own name, bio and address" do
      head = head_of("/@maria", agent)

      expect(response).to have_http_status(:ok)
      expect(head).to include("<title>Maria Lopez (@maria) · thin.ly</title>")
      expect(meta(head, "property", "og:title")).to eq("Maria Lopez (@maria) · thin.ly")
      expect(meta(head, "property", "og:description")).to eq("Pet portraits in watercolour.")
      expect(meta(head, "name", "description")).to eq("Pet portraits in watercolour.")
      expect(meta(head, "property", "og:url")).to end_with("/@maria")
      expect(meta(head, "property", "og:type")).to eq("profile")
      expect(meta(head, "name", "twitter:card")).to eq("summary")
      expect(head).to include(%(<link rel="canonical" href="#{SalesMessages.app_origin}/@maria" />))
      expect(head.scan(/property="og:title"/).size).to eq(1)
    end
  end

  it "describes the page for search engines (JSON-LD)" do
    head = head_of("/@maria", "Googlebot/2.1")

    json = head[%r{<script type="application/ld\+json">(.*?)</script>}m, 1]
    data = JSON.parse(json)
    expect(data["@type"]).to eq("ProfilePage")
    expect(data["mainEntity"]).to include("@type" => "Person", "name" => "Maria Lopez", "alternateName" => "@maria")
  end

  it "says only the handle for a private page, and asks not to be indexed" do
    creator.profile.update!(privacy: creator.profile.privacy.merge("is_public" => false))

    head = head_of("/@maria", "Twitterbot/1.0")

    expect(head).to include("<title>@maria · thin.ly</title>")
    expect(head).not_to include("Maria Lopez")
    expect(head).not_to include("watercolour")
    expect(head).not_to include("application/ld+json")
    expect(meta(head, "name", "robots")).to eq("noindex, nofollow")
  end

  it "asks not to index a handle that doesn't exist" do
    head = head_of("/@nobody-here", "Twitterbot/1.0")

    expect(meta(head, "name", "robots")).to eq("noindex, nofollow")
  end

  it "can't be used to inject markup" do
    creator.profile.update!(display_name: %(Maria"><script>alert(1)</script>), bio: %(</script><script>alert(2)</script> & "quotes"))

    body = head_of("/@maria", "Twitterbot/1.0")

    expect(body).not_to include("<script>alert")
    expect(body).not_to match(%r{</script><script>})
    expect(body).to include("&quot;&gt;&lt;script&gt;")
  end

  # Compared with the shell file itself rather than its wording, which the
  # front end owns: onetime's update-ui pull requests rewrite it.
  it "leaves every other page's head exactly as it was" do
    shell = Rails.root.join("app/views/static/ui.html").read

    %w[/links /pricing-plans].each do |path|
      get path, headers: { "Accept" => "text/html" }

      expect(response.body).to eq(shell)
    end
  end
end
