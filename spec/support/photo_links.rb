require "net/http"

# The internet, as far as MediaImport can tell, for specs that bring photos in
# from links: DNS answers and the HTTP response for each link, so nothing
# leaves the machine. Every request is logged with the address it was pinned
# to and how it was set up.
#
#   photo_links(dns: { "photos.example" => [PhotoLinks::PUBLIC_IP] },
#               routes: { "https://photos.example/cup.jpg" => { body: File.binread(jpeg) } })
#   fetched_links.last[:ipaddr] # => "93.184.216.34"
#
# A route takes `status` (default 200), `body`, `type` (Content-Type),
# `headers`, `length` (a Content-Length to claim; `false` sends none) and
# `raise` (an exception the connection raises).
module PhotoLinks
  PUBLIC_IP = "93.184.216.34".freeze

  class FakeHttp
    attr_accessor :ipaddr, :use_ssl, :verify_mode, :open_timeout, :ssl_timeout, :read_timeout, :write_timeout, :max_retries
    attr_reader :address, :port, :proxy

    def initialize(address, port, proxy, routes, log)
      @address = address
      @port = port
      @proxy = proxy
      @routes = routes
      @log = log
    end

    def start
      yield self
    end

    def request(request)
      url = "https://#{address}#{request.path}"
      @log << { url: url, ipaddr: ipaddr, proxy: proxy, use_ssl: use_ssl, verify_mode: verify_mode, open_timeout: open_timeout,
                ssl_timeout: ssl_timeout, read_timeout: read_timeout, max_retries: max_retries, accept_encoding: request["Accept-Encoding"] }
      route = @routes.fetch(url) { { status: 404 } }
      raise route[:raise] if route[:raise]

      response = PhotoLinks.response(route)
      yield response if block_given?
      response
    end
  end

  def self.response(route)
    status = (route[:status] || 200).to_s
    response = Net::HTTPResponse::CODE_TO_OBJ.fetch(status).new("1.1", status, "")
    body = route[:body].to_s.b
    response["Content-Type"] = route[:type] || "image/jpeg"
    response["Content-Length"] = (route[:length] || body.bytesize).to_s unless route[:length] == false
    (route[:headers] || {}).each { |name, value| response[name] = value }
    chunks = (0...body.bytesize).step(64.kilobytes).map { |offset| body.byteslice(offset, 64.kilobytes) }
    response.define_singleton_method(:read_body) { |*, &block| chunks.each { |chunk| block.call(chunk) } }
    response
  end

  def photo_links(dns: {}, routes: {})
    @fetched_links = []
    allow(MediaImport).to receive(:addresses_for) { |host| dns.fetch(host, []) }
    allow(Net::HTTP).to receive(:new) { |host, port, proxy = :ENV| FakeHttp.new(host, port, proxy, routes, @fetched_links) }
  end

  def fetched_links = @fetched_links || []

  # Bytes that start the way each kind of photo does: enough for MediaImport's
  # look at the first bytes (not a photo ImageMagick could read).
  def photo_bytes(kind = :jpeg, size: 2_048)
    head = {
      jpeg: "\xFF\xD8\xFF\xE0".b, png: "\x89PNG\r\n\x1A\n".b, webp: "RIFF\x00\x00\x00\x00WEBPVP8 ".b,
      heic: "\x00\x00\x00\x18ftypheic".b, gif: "GIF89a".b, html: "<!doctype html>".b
    }.fetch(kind)
    head + ("\x00".b * (size - head.bytesize))
  end
end

RSpec.configure do |config|
  config.include PhotoLinks
end
