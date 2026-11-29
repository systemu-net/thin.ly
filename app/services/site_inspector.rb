require "net/http"
require "socket"
require "ipaddr"

# Reads a customer's page so thin.ly can fill in the brief instead of asking
# for it: brand name, what is on offer, who it seems to be for, what a visitor
# is meant to do.
#
# This fetches a URL supplied by a user, so it is written as a hardened client:
#   * http/https on the default ports only;
#   * the host is resolved first and EVERY address must be public — loopback,
#     private ranges, link-local (cloud metadata) and friends are refused;
#   * the connection is pinned to the address that was checked, so a second DNS
#     answer cannot redirect it somewhere internal;
#   * redirects are followed by hand and re-checked each hop;
#   * hard limits on time and bytes.
#
# It never raises. A page that cannot be read yields { "ok" => false, … } and
# the planner carries on with whatever the customer typed.
class SiteInspector
  MAX_BYTES = 400_000
  OPEN_TIMEOUT = 3
  READ_TIMEOUT = 4
  MAX_REDIRECTS = 3
  USER_AGENT = "thinly-site-inspector/1.0 (+https://thin.ly)".freeze

  BLOCKED_RANGES = %w[
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
    192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24
    203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
    ::/128 ::1/128 ::ffff:0:0/96 64:ff9b::/96 fc00::/7 fe80::/10 ff00::/8
  ].map { |cidr| IPAddr.new(cidr) }.freeze

  AUDIENCE_SIGNALS = {
    "developers" => /\b(api|apis|sdk|developers?|open[- ]source|github|codebase|cli|devops|kubernetes|docker|deploy|framework|programming|engineers?|terminal|repositor(y|ies)|ide|code editor|self[- ]hosted|llm)\b/i,
    "ecommerce" => /\b(shop|store|cart|free shipping|buy now|collections?|checkout|add to cart|returns|in stock|bestsellers?)\b/i,
    "b2b" => /\b(teams?|enterprise|b2b|saas|book a demo|request a demo|workflows?|crm|pipeline|compliance|for businesses|roi|stakeholders?|procurement)\b/i,
    "local" => /\b(near you|visit us|opening hours|book a table|appointments?|our location|directions|clinic|restaurant|salon|walk[- ]ins?|neighbou?rhood)\b/i,
    "creators" => /\b(podcast|newsletter|subscribe|youtube|stream(ing|er)?|community|fans|patreon|album|artist|episodes?|creator)\b/i
  }.freeze

  GOAL_SIGNALS = [
    [ "event",   /\b(register now|save your seat|webinar|conference|tickets?|rsvp|meetup)\b/i ],
    [ "sales",   /\b(add to cart|buy now|shop now|checkout|free shipping|order now)\b/i ],
    [ "leads",   /\b(book a demo|request a demo|contact sales|get a quote|talk to sales)\b/i ],
    [ "signups", /\b(sign up|get started|start free|free trial|create (an )?account|download|install)\b/i ]
  ].freeze

  def self.call(url) = new(url).call

  def self.public_address?(address)
    ip = address.is_a?(IPAddr) ? address : IPAddr.new(address.to_s)
    BLOCKED_RANGES.none? { |range| range.include?(ip) }
  rescue IPAddr::InvalidAddressError
    false
  end

  def initialize(url, fetcher: nil)
    @url = url.to_s.strip
    @fetcher = fetcher
  end

  def call
    html, final_url = @fetcher ? @fetcher.call(@url) : fetch(@url)
    return failure("That page did not return HTML we could read.") if html.blank?

    describe(html, final_url || @url)
  rescue StandardError => e
    Rails.logger.info("[SiteInspector] #{@url.inspect}: #{e.class}: #{e.message}")
    failure("We could not read that page.")
  end

  private

  def failure(message)
    { "ok" => false, "url" => @url, "error" => message }
  end

  # ── Fetch ──────────────────────────────────────────────────────────────────

  def fetch(url, redirects_left = MAX_REDIRECTS)
    uri = URI.parse(url)
    raise ArgumentError, "unsupported URL" unless uri.is_a?(URI::HTTP) && uri.host.present?
    raise ArgumentError, "unsupported port" unless [ 80, 443 ].include?(uri.port)

    address = resolve_public_address(uri.host)

    http = Net::HTTP.new(uri.host, uri.port)
    http.ipaddr = address
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = OPEN_TIMEOUT
    http.read_timeout = READ_TIMEOUT
    http.max_retries = 0

    request = Net::HTTP::Get.new(uri.request_uri.presence || "/")
    request["User-Agent"] = USER_AGENT
    request["Accept"] = "text/html,application/xhtml+xml"
    request["Accept-Language"] = "en"

    body = +""
    location = nil
    html = false

    http.start do |conn|
      conn.request(request) do |response|
        case response
        when Net::HTTPRedirection
          location = response["location"]
        when Net::HTTPSuccess
          html = response.content_type.to_s.include?("html")
          if html
            response.read_body do |chunk|
              body << chunk
              break if body.bytesize >= MAX_BYTES
            end
          end
        end
      end
    end

    if location.present?
      raise ArgumentError, "too many redirects" if redirects_left <= 0

      return fetch(URI.join(url, location).to_s, redirects_left - 1)
    end

    [ html ? body : nil, url ]
  end

  # Every address the name resolves to must be public; the first is used.
  def resolve_public_address(host)
    addresses = Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map(&:ip_address).uniq
    raise ArgumentError, "host does not resolve" if addresses.empty?
    raise ArgumentError, "host resolves to a non-public address" unless addresses.all? { |a| self.class.public_address?(a) }

    addresses.find { |a| !a.include?(":") } || addresses.first
  end

  # ── Describe ───────────────────────────────────────────────────────────────

  def describe(html, final_url)
    doc = Nokogiri::HTML(html.to_s.scrub.byteslice(0, MAX_BYTES).to_s.scrub)

    title = clean(meta(doc, "og:title") || doc.at_css("title")&.text)
    description = clean(meta(doc, "og:description") || meta(doc, "description") || meta(doc, "twitter:description"))
    headings = doc.css("h1, h2").first(8).map { |n| clean(n.text) }.compact_blank
    description ||= headings.first
    buttons = doc.css("a, button").first(120).map { |n| clean(n.text) }.compact_blank.select { |t| t.length <= 40 }

    corpus = [ title, description, *headings, *buttons ].compact.join(" · ")

    {
      "ok" => true,
      "url" => final_url,
      "title" => title&.truncate(140),
      "description" => description&.truncate(300),
      "brand" => brand_from(doc, title, final_url),
      "image" => absolute(meta(doc, "og:image"), final_url),
      "audience" => infer_audience(corpus),
      "goal" => infer_goal(buttons.join(" · ")),
      "headings" => headings.first(4)
    }
  end

  def meta(doc, name)
    node = doc.at_css(%(meta[property="#{name}"], meta[name="#{name}"]))
    node && node["content"].presence
  end

  def clean(text)
    text.to_s.gsub(/\s+/, " ").strip.presence
  end

  def absolute(src, base)
    return nil if src.blank?

    uri = URI.join(base, src)
    uri.is_a?(URI::HTTP) ? uri.to_s : nil
  rescue URI::Error
    nil
  end

  # og:site_name when the page offers it; otherwise the piece of the <title>
  # that matches the domain; otherwise the domain itself.
  def brand_from(doc, title, url)
    site_name = clean(meta(doc, "og:site_name"))
    return site_name.truncate(40) if site_name.present?

    label = URI.parse(url).host.to_s.sub(/\Awww\./, "").split(".").first.to_s
    segments = title.to_s.split(/\s+[|–—·:-]\s+/).map(&:strip).compact_blank
    match = segments.find { |s| s.downcase.delete("^a-z0-9").include?(label.downcase.delete("^a-z0-9")) && s.length <= 40 }
    match || label.capitalize.presence
  rescue URI::InvalidURIError
    nil
  end

  def infer_audience(corpus)
    scores = AUDIENCE_SIGNALS.transform_values { |pattern| corpus.scan(pattern).size }
    best, hits = scores.max_by { |_key, count| count }
    hits.to_i >= 2 ? best : nil
  end

  def infer_goal(button_text)
    GOAL_SIGNALS.each { |goal, pattern| return goal if button_text.match?(pattern) }
    nil
  end
end
