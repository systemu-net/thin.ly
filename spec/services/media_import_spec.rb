require "rails_helper"
require "support/photo_links"

# Bringing a photo in from a link (MCP's create_post, POST /api/v1/media with
# a url). The link comes from a caller, so most of this is about what it
# refuses: anything but https, anything but public addresses (checked after
# DNS, and again on every redirect), anything but photos, anything too big.
RSpec.describe MediaImport do
  let(:user) { create(:user) }
  let(:dir) { Pathname(Dir.mktmpdir("media-import-spec")) }
  let(:public_ip) { PhotoLinks::PUBLIC_IP }

  before do
    MediaStorage.backend = MediaStorage::Local.new(dir.join("store"))
    allow(MediaProcessJob).to receive(:perform_later)
  end

  after do
    MediaStorage.backend = nil
    FileUtils.rm_rf(dir)
  end

  def import(url, **options) = described_class.call(user: user, url: url, **options)

  def refusal(url)
    import(url)
    raise "expected #{url} to be refused"
  rescue MediaImport::Error => e
    e.message
  end

  it "brings in a photo from a public https link, connecting only to the address it checked" do
    photo_links(dns: { "photos.example" => [ public_ip ] }, routes: { "https://photos.example/cup.jpg?w=2" => { body: photo_bytes(size: 4_096) } })

    asset = import("https://photos.example/cup.jpg?w=2", alt_text: "A blue cup\u0000 on a sill ")

    expect(asset).to have_attributes(user: user, status: "uploaded", content_type: "image/jpeg", byte_size: 4_096,
                                     alt_text: "A blue cup on a sill")
    expect(MediaStorage.backend.head(asset.upload_key)).to eq(byte_size: 4_096)
    expect(MediaProcessJob).to have_received(:perform_later).with(asset.id)
    expect(fetched_links.sole).to include(url: "https://photos.example/cup.jpg?w=2", ipaddr: public_ip, proxy: nil, use_ssl: true,
                                          verify_mode: OpenSSL::SSL::VERIFY_PEER, open_timeout: MediaImport::OPEN_TIMEOUT,
                                          ssl_timeout: MediaImport::OPEN_TIMEOUT, read_timeout: MediaImport::READ_TIMEOUT,
                                          max_retries: 0, accept_encoding: "identity")
  end

  it "tells JPEG, PNG, WebP and HEIC from their bytes, whatever the server calls them, and takes nothing else" do
    routes = %i[jpeg png webp heic gif html].to_h do |kind|
      [ "https://photos.example/#{kind}", { body: photo_bytes(kind), type: "application/octet-stream" } ]
    end
    photo_links(dns: { "photos.example" => [ public_ip ] }, routes: routes)

    types = %i[jpeg png webp heic].map { |kind| import("https://photos.example/#{kind}").content_type }

    expect(types).to eq(%w[image/jpeg image/png image/webp image/heic])
    expect(refusal("https://photos.example/gif")).to eq("That link isn't a JPEG, PNG, WebP or HEIC photo.")
    expect(refusal("https://photos.example/html")).to eq("That link isn't a JPEG, PNG, WebP or HEIC photo.")
    expect(MediaAsset.count).to eq(4)
  end

  it "takes https links only, on the usual port and without a password in them" do
    photo_links(dns: { "photos.example" => [ public_ip ] })

    expect(refusal("http://photos.example/cup.jpg")).to eq("Use an https:// link to the photo.")
    expect(refusal("ftp://photos.example/cup.jpg")).to eq("Use an https:// link to the photo.")
    expect(refusal("photos.example/cup.jpg")).to eq("Use an https:// link to the photo.")
    expect(refusal("https://photos.example:8443/cup.jpg")).to eq("Use a link on the standard https port.")
    expect(refusal("https://me:secret@photos.example/cup.jpg")).to eq("Use a link without a name or password in it.")
    expect(refusal("https://photos example/cup.jpg")).to eq("That isn't a link we can read.")
    expect(fetched_links).to be_empty
  end

  it "refuses private, loopback, link-local and other non-public addresses, by name or written out, before connecting" do
    photo_links(dns: {
      "intranet.example" => [ "10.0.0.5" ], "metadata.example" => [ "169.254.169.254" ], "loopback.example" => [ "127.0.0.1" ],
      "shared.example" => [ "100.64.0.9" ], "v6-loopback.example" => [ "::1" ], "v6-private.example" => [ "fd12:3456::1" ],
      "v6-mapped.example" => [ "::ffff:10.0.0.1" ], "nat64.example" => [ "64:ff9b::a00:1" ],
      "one-bad-answer.example" => [ public_ip, "192.168.1.20" ]
    })

    %w[intranet metadata loopback shared v6-loopback v6-private v6-mapped nat64 one-bad-answer].each do |name|
      expect(refusal("https://#{name}.example/cup.jpg")).to eq("That link points to a private network. Use a public link to the photo.")
    end
    %w[https://127.0.0.1/cup.jpg https://169.254.169.254/latest/meta-data https://[::1]/cup.jpg https://[fe80::1]/cup.jpg
       https://0.0.0.0/cup.jpg].each do |url|
      expect(refusal(url)).to eq("That link points to a private network. Use a public link to the photo.")
    end
    expect(refusal("https://nowhere.example/cup.jpg")).to eq("We couldn't find the server for that link.")
    expect(fetched_links).to be_empty
    expect(MediaAsset.count).to eq(0)
  end

  it "follows a redirect only to another public https address, checking each one" do
    photo_links(
      dns: { "photos.example" => [ public_ip ], "cdn.example" => [ "151.101.1.1" ], "inside.example" => [ "10.1.2.3" ] },
      routes: {
        "https://photos.example/moved" => { status: 301, headers: { "Location" => "https://cdn.example/cup.jpg" } },
        "https://cdn.example/cup.jpg" => { body: photo_bytes },
        "https://photos.example/relative" => { status: 302, headers: { "Location" => "/moved" } },
        "https://photos.example/to-http" => { status: 302, headers: { "Location" => "http://cdn.example/cup.jpg" } },
        "https://photos.example/to-inside" => { status: 302, headers: { "Location" => "https://inside.example/cup.jpg" } },
        "https://photos.example/to-metadata" => { status: 307, headers: { "Location" => "https://169.254.169.254/latest/meta-data/" } },
        "https://photos.example/loop" => { status: 302, headers: { "Location" => "https://photos.example/loop" } },
        "https://photos.example/nowhere" => { status: 302 }
      }
    )

    asset = import("https://photos.example/relative")
    expect(asset.content_type).to eq("image/jpeg")
    expect(fetched_links.map { |fetch| [ fetch[:url], fetch[:ipaddr] ] }).to eq([
      [ "https://photos.example/relative", public_ip ], [ "https://photos.example/moved", public_ip ], [ "https://cdn.example/cup.jpg", "151.101.1.1" ]
    ])

    fetched_links.clear
    expect(refusal("https://photos.example/to-http")).to eq("Use an https:// link to the photo.")
    expect(refusal("https://photos.example/to-inside")).to eq("That link points to a private network. Use a public link to the photo.")
    expect(refusal("https://photos.example/to-metadata")).to eq("That link points to a private network. Use a public link to the photo.")
    expect(fetched_links.map { |fetch| fetch[:url] }).to eq(%w[https://photos.example/to-http https://photos.example/to-inside https://photos.example/to-metadata])

    fetched_links.clear
    expect(refusal("https://photos.example/loop")).to eq("That link redirects too many times.")
    expect(fetched_links.size).to eq(MediaImport::MAX_REDIRECTS + 1)
    expect(refusal("https://photos.example/nowhere")).to eq("That link redirects without saying where.")
  end

  it "keeps to the size cap, whether or not the server says how big the photo is" do
    over = MediaAsset::MAX_IMAGE_BYTES + 1
    photo_links(dns: { "photos.example" => [ public_ip ] }, routes: {
      "https://photos.example/says-huge" => { body: photo_bytes, length: over },
      "https://photos.example/is-huge" => { body: photo_bytes(size: over), length: false },
      "https://photos.example/empty" => { body: "" },
      "https://photos.example/gone" => { status: 404, body: "Not found", type: "text/html" }
    })

    expect(refusal("https://photos.example/says-huge")).to eq("That photo is over 25 MB.")
    expect(refusal("https://photos.example/is-huge")).to eq("That photo is over 25 MB.")
    expect(refusal("https://photos.example/empty")).to eq("That link gave us an empty file.")
    expect(refusal("https://photos.example/gone")).to eq("That link didn't give us a photo (the server answered 404).")
    expect(MediaAsset.count).to eq(0)
  end

  it "gives up on a server that's too slow or a connection that fails, in plain words" do
    photo_links(dns: { "photos.example" => [ public_ip ] }, routes: {
      "https://photos.example/slow" => { raise: Net::ReadTimeout },
      "https://photos.example/no-answer" => { raise: Net::OpenTimeout },
      "https://photos.example/bad-cert" => { raise: OpenSSL::SSL::SSLError },
      "https://photos.example/refused" => { raise: Errno::ECONNREFUSED }
    })

    expect(refusal("https://photos.example/slow")).to eq("That link took too long to answer.")
    expect(refusal("https://photos.example/no-answer")).to eq("That link took too long to answer.")
    expect(refusal("https://photos.example/bad-cert")).to eq("That link's secure connection didn't check out.")
    expect(refusal("https://photos.example/refused")).to eq("We couldn't download a photo from that link.")
  end

  it "stops a download that drips in past its deadline" do
    photo_links(dns: { "photos.example" => [ public_ip ] }, routes: { "https://photos.example/drip" => { body: photo_bytes(size: 200.kilobytes) } })
    clock = 0.0
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock += 10 }

    expect(refusal("https://photos.example/drip")).to eq("That link took too long to download.")
  end

  it "leaves nothing behind when the photo can't be stored" do
    photo_links(dns: { "photos.example" => [ public_ip ] }, routes: { "https://photos.example/cup.jpg" => { body: photo_bytes } })
    allow(MediaStorage.backend).to receive(:upload).and_raise(IOError, "disk full")

    expect(refusal("https://photos.example/cup.jpg")).to eq("We couldn't save that photo. Try again in a moment.")
    expect(MediaAsset.count).to eq(0)
  end

  it "says so when photos aren't switched on" do
    allow(MediaStorage).to receive(:configured?).and_return(false)

    expect(refusal("https://photos.example/cup.jpg")).to eq("Photos aren't switched on here yet.")
  end

  it "knows which addresses are public" do
    expect(%w[93.184.216.34 151.101.1.1 2606:4700:4700::1111 2a00:1450:4001:80b::200e].map { |ip| described_class.public_address?(ip) }).to all(be(true))
    expect(%w[10.0.0.1 172.16.5.4 192.168.0.1 127.0.0.1 169.254.169.254 100.64.0.1 0.0.0.0 255.255.255.255 224.0.0.1 198.18.0.1
              ::1 :: fc00::1 fe80::1 ff02::1 ::ffff:127.0.0.1 64:ff9b::7f00:1 2002:7f00:1::1 2001:db8::1 not-an-ip]
             .map { |ip| described_class.public_address?(ip) }).to all(be(false))
  end
end
