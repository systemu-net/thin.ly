require "net/http"
require "ipaddr"
require "socket"

# Brings a photo in from a link, for AI agents and API clients that have a
# photo's address rather than its bytes: MCP's create_post, and
# POST /api/v1/media with { url }. The photo then goes through the same
# pipeline as an upload (MediaProcessJob): its sizes are made, its metadata
# is stripped and it's checked before anyone sees it.
#
#   asset = MediaImport.call(user: user, url: "https://example.com/cup.jpg", alt_text: "A blue cup")
#   asset.status # => "uploaded" (sizes on their way), or already "ready" when jobs run inline
#
# The address comes from the caller, so the fetch is fenced in:
#   * https only, on the default port, with no name or password in the link;
#   * the host is resolved first and every address it has must be public:
#     loopback, private, link-local (cloud metadata), shared, multicast,
#     documentation and reserved ranges are refused, IPv4 and IPv6 alike;
#   * the connection goes to the address that was checked, never through a
#     proxy, so a second DNS answer can't send it anywhere else;
#   * redirects are followed by hand, at most MAX_REDIRECTS, each one
#     checked the same way;
#   * JPEG, PNG, WebP or HEIC only, told from the file's own first bytes
#     (never its name or claimed type);
#   * at most MediaAsset::MAX_IMAGE_BYTES, and hard limits on time.
#
# A refusal raises MediaImport::Error with a message that can be shown as is.
class MediaImport
  class Error < StandardError; end

  MAX_REDIRECTS = 3
  OPEN_TIMEOUT = 5
  READ_TIMEOUT = 10
  # The whole fetch, redirects included: a server that drips bytes slowly
  # can't hold a worker past this.
  DEADLINE = 30
  USER_AGENT = "thinly-photo-import/1.0 (+https://thin.ly)".freeze
  # MediaPipeline.sniff's answer → the type the asset records. No GIF here:
  # links bring photos.
  TYPES = { "jpeg" => "image/jpeg", "png" => "image/png", "webp" => "image/webp", "heic" => "image/heic" }.freeze
  SNIFF_BYTES = 16

  BLOCKED_RANGES = %w[
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
    192.0.0.0/24 192.0.2.0/24 192.31.196.0/24 192.52.193.0/24 192.88.99.0/24 192.168.0.0/16
    192.175.48.0/24 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
    ::/96 ::ffff:0:0/96 64:ff9b::/96 64:ff9b:1::/48 100::/64 2001::/32 2001:db8::/32 2002::/16
    fc00::/7 fe80::/10 fec0::/10 ff00::/8
  ].map { |range| IPAddr.new(range) }.freeze

  def self.call(user:, url:, alt_text: nil) = new(user: user, url: url, alt_text: alt_text).call

  def self.public_address?(address)
    ip = address.is_a?(IPAddr) ? address : IPAddr.new(address.to_s)
    BLOCKED_RANGES.none? { |range| range.include?(ip) }
  rescue IPAddr::Error
    false
  end

  # Every address the host resolves to. Specs stub this.
  def self.addresses_for(host)
    Addrinfo.getaddrinfo(host, 443, nil, :STREAM, nil, 0, timeout: OPEN_TIMEOUT).map(&:ip_address).uniq
  rescue SocketError, IOError, SystemCallError
    []
  end

  def initialize(user:, url:, alt_text: nil)
    @user = user
    @url = url.to_s.strip
    @alt_text = alt_text.to_s.gsub(/[[:cntrl:]]/, " ").squish.first(MediaAsset::ALT_TEXT_LIMIT).presence
  end

  def call
    raise Error, "Photos aren't switched on here yet." unless MediaStorage.photo_uploads_enabled?(user)
    raise Error, RekognitionUsage::PAUSED if Rails.env.production? && !RekognitionUsage.available?

    Tempfile.create([ "media-import", ".bin" ], binmode: true) do |file|
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DEADLINE
      reader = download(file)
      file.flush
      store(file.path, reader, file.size)
    end
  end

  private

  attr_reader :user, :url, :alt_text

  # The same steps as an upload: the original under the asset's upload key,
  # then "uploaded" and the sizes queued (Api::V1::MediaController#complete).
  def store(path, reader, byte_size)
    content_type = TYPES.fetch(reader)
    asset = user.media_assets.create!(content_type: content_type, byte_size: byte_size, alt_text: alt_text)
    begin
      MediaStorage.backend.upload(asset.upload_key, path, content_type: content_type, cache_control: "private, no-store")
    rescue StandardError => e
      Rails.logger.warn("[MediaImport] storing #{asset.id} failed: #{e.class}: #{e.message}")
      asset.destroy
      raise Error, "We couldn't save that photo. Try again in a moment."
    end
    asset.update!(status: "uploaded", uploaded_at: Time.current)
    MediaProcessJob.perform_later(asset.id)
    asset.reload
  end

  # Follows the link (and its redirects) into `file`; answers the reader for
  # what arrived.
  def download(file)
    current = url
    (MAX_REDIRECTS + 1).times do
      uri = checked_uri(current)
      address = public_address(uri.host)
      outcome, value = transfer(uri, address, file)
      return value if outcome == :photo

      current = value
    end
    raise Error, "That link redirects too many times."
  end

  def checked_uri(value)
    uri = URI.parse(value.to_s)
    raise Error, "Use an https:// link to the photo." unless uri.is_a?(URI::HTTPS) && uri.host.present?
    raise Error, "Use a link on the standard https port." unless uri.port == 443
    raise Error, "Use a link without a name or password in it." if uri.userinfo.present?

    uri
  rescue URI::Error
    raise Error, "That isn't a link we can read."
  end

  # The address to connect to: the host's, when every address it has is public.
  def public_address(host)
    host = host.delete_prefix("[").delete_suffix("]")
    literal = begin
      IPAddr.new(host)
    rescue IPAddr::Error
      nil
    end
    addresses = literal ? [ literal.to_s ] : self.class.addresses_for(host)
    raise Error, "We couldn't find the server for that link." if addresses.empty?
    raise Error, "That link points to a private network. Use a public link to the photo." unless addresses.all? { |a| self.class.public_address?(a) }

    addresses.find { |a| IPAddr.new(a).ipv4? } || addresses.first
  end

  # One request. => [:photo, reader] with the body in `file`, or
  # [:redirect, next_url].
  def transfer(uri, address, file)
    http = Net::HTTP.new(uri.host, uri.port, nil) # nil: never through a proxy
    http.ipaddr = address
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.open_timeout = OPEN_TIMEOUT
    http.ssl_timeout = OPEN_TIMEOUT
    http.read_timeout = READ_TIMEOUT
    http.write_timeout = READ_TIMEOUT
    http.max_retries = 0

    request = Net::HTTP::Get.new(uri.request_uri.presence || "/")
    request["User-Agent"] = USER_AGENT
    request["Accept"] = "image/jpeg,image/png,image/webp,image/heic;q=0.9,image/*;q=0.5"
    request["Accept-Encoding"] = "identity"

    outcome = nil
    http.start do |conn|
      conn.request(request) do |response|
        outcome = answer(response, uri, file)
      end
    end
    outcome
  rescue Error
    raise
  rescue OpenSSL::SSL::SSLError
    raise Error, "That link's secure connection didn't check out."
  rescue Timeout::Error, Errno::ETIMEDOUT
    raise Error, "That link took too long to answer."
  rescue IOError, SystemCallError, SocketError, Net::HTTPBadResponse, Zlib::Error
    raise Error, "We couldn't download a photo from that link."
  end

  def answer(response, uri, file)
    case response
    when Net::HTTPRedirection
      location = response["location"].to_s.strip
      raise Error, "That link redirects without saying where." if location.empty?

      [ :redirect, URI.join(uri.to_s, location).to_s ]
    when Net::HTTPSuccess
      [ :photo, read_photo(response, file) ]
    else
      raise Error, "That link didn't give us a photo (the server answered #{response.code})."
    end
  rescue URI::Error
    raise Error, "That link redirects somewhere we can't read."
  end

  def read_photo(response, file)
    declared = response["content-length"].to_i
    raise Error, too_large if declared > MediaAsset::MAX_IMAGE_BYTES

    file.rewind
    file.truncate(0)
    head = +"".b
    reader = nil
    bytes = 0
    response.read_body do |chunk|
      bytes += chunk.bytesize
      raise Error, too_large if bytes > MediaAsset::MAX_IMAGE_BYTES
      raise Error, "That link took too long to download." if Process.clock_gettime(Process::CLOCK_MONOTONIC) > @deadline

      file.write(chunk)
      next if reader

      head << chunk.b.byteslice(0, SNIFF_BYTES - head.bytesize) if head.bytesize < SNIFF_BYTES
      reader = sniff(head) if head.bytesize >= SNIFF_BYTES
    end
    reader ||= sniff(head) if bytes.positive?
    raise Error, "That link gave us an empty file." if bytes.zero?
    raise Error, not_a_photo unless reader

    reader
  end

  # The reader for these first bytes, refusing anything but our four types as
  # soon as it's clear.
  def sniff(head)
    found = MediaPipeline.sniff_bytes(head)
    raise Error, not_a_photo unless TYPES.key?(found)

    found
  end

  def too_large = "That photo is over #{MediaAsset::MAX_IMAGE_BYTES / 1.megabyte} MB."
  def not_a_photo = "That link isn't a JPEG, PNG, WebP or HEIC photo."
end
