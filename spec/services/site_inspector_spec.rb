require "rails_helper"

RSpec.describe SiteInspector do
  def inspect_html(html, url: "https://www.levelcode.ai/")
    described_class.new(url, fetcher: ->(_url) { [ html, url ] }).call
  end

  describe "reading a page" do
    let(:html) do
      <<~HTML
        <html><head>
          <title>LevelCode — the AI-native code editor</title>
          <meta name="description" content="An open-source code editor that reads your codebase and ships changes.">
          <meta property="og:image" content="/og.png">
        </head><body>
          <h1>Ship code with an agent you can trust</h1>
          <h2>Open source. Works with your own API key.</h2>
          <a href="/download">Download for macOS</a> <a href="/docs">Read the CLI docs</a>
          <p>Built for developers who live in the terminal and review every diff on GitHub.</p>
        </body></html>
      HTML
    end

    it "finds the brand, the pitch, the audience and the goal" do
      result = inspect_html(html)

      expect(result).to include(
        "ok" => true,
        "brand" => "LevelCode",
        "description" => "An open-source code editor that reads your codebase and ships changes.",
        "audience" => "developers",
        "goal" => "signups",
        "image" => "https://www.levelcode.ai/og.png"
      )
    end

    it "prefers the site name the page declares" do
      result = inspect_html(%(<html><head><meta property="og:site_name" content="Acme Cloud"><title>Home</title></head></html>))

      expect(result["brand"]).to eq("Acme Cloud")
    end

    it "does not guess an audience from a single stray word" do
      result = inspect_html("<html><head><title>Bakery</title></head><body><h1>Fresh bread daily</h1><p>Our team bakes.</p></body></html>",
                            url: "https://bakery.example/")

      expect(result["audience"]).to be_nil
      expect(result["brand"]).to eq("Bakery")
    end

    it "reports failure instead of raising" do
      expect(inspect_html(nil)).to include("ok" => false)
      expect(described_class.new("https://x.example", fetcher: ->(_) { raise Errno::ECONNREFUSED }).call).to include("ok" => false)
    end
  end

  describe "refusing to be used as a proxy into private networks" do
    it "treats only public addresses as fetchable" do
      %w[127.0.0.1 10.0.0.5 172.16.4.1 192.168.1.1 169.254.169.254 100.64.0.1 0.0.0.0 ::1 fe80::1 fd00::1 ::ffff:127.0.0.1].each do |address|
        expect(described_class.public_address?(address)).to be(false), address
      end
      %w[93.184.216.34 8.8.8.8 2606:4700:4700::1111].each do |address|
        expect(described_class.public_address?(address)).to be(true), address
      end
    end

    it "does not fetch a host that resolves to an internal address" do
      allow(Addrinfo).to receive(:getaddrinfo).and_return([ Addrinfo.tcp("169.254.169.254", 80) ])
      expect(Net::HTTP).not_to receive(:new)

      expect(described_class.call("http://metadata.internal.example/latest/meta-data/")).to include("ok" => false)
    end

    it "does not fetch when any of several answers is internal" do
      allow(Addrinfo).to receive(:getaddrinfo).and_return([ Addrinfo.tcp("93.184.216.34", 80), Addrinfo.tcp("10.0.0.7", 80) ])
      expect(Net::HTTP).not_to receive(:new)

      expect(described_class.call("http://rebind.example/")).to include("ok" => false)
    end

    it "refuses other schemes and ports" do
      expect(Net::HTTP).not_to receive(:new)

      expect(described_class.call("file:///etc/passwd")).to include("ok" => false)
      expect(described_class.call("ftp://example.com/")).to include("ok" => false)
      expect(described_class.call("http://example.com:6379/")).to include("ok" => false)
    end
  end
end
