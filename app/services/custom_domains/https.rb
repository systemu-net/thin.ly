require "net/http"

module CustomDomains
  # The end-to-end proof that a domain works: fetch
  # https://<hostname>/.well-known/thinly-domain and expect this app's answer
  # for that hostname. A 200 from us means DNS, the certificate and routing all
  # work together.
  #
  # The fetch goes to a customer-supplied name, so it is fenced in:
  # - it connects only to an address the check itself resolved, so DNS
  #   rebinding can't swap the address between the look and the fetch;
  # - it never connects to private, loopback, link-local or shared addresses;
  # - it uses short timeouts and follows no redirects.
  class Https
    PATH = "/.well-known/thinly-domain".freeze
    BLOCKED = %w[0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
                 192.0.0.0/24 192.168.0.0/16 198.18.0.0/15 224.0.0.0/4 240.0.0.0/4].map { |range| IPAddr.new(range) }.freeze

    def initialize(timeout: Check::TIMEOUT)
      @timeout = timeout
    end

    # [ok, detail]
    def check(hostname, addresses)
      ip = addresses.find { |address| public_address?(address) }
      return [ false, "no public address" ] unless ip

      http = Net::HTTP.new(hostname, 443)
      http.ipaddr = ip
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.open_timeout = http.read_timeout = http.ssl_timeout = @timeout
      response = http.request(Net::HTTP::Get.new(PATH, "User-Agent" => "thin.ly domain check", "Accept" => "application/json"))
      answer = JSON.parse(response.body.to_s) rescue {}
      ok = response.code == "200" && answer["domain"] == hostname
      [ ok, ok ? "ok" : "unexpected answer (#{response.code})" ]
    rescue OpenSSL::SSL::SSLError
      [ false, "certificate not ready" ]
    rescue StandardError => e
      [ false, "no HTTPS answer yet (#{e.class.name.demodulize})" ]
    end

    def public_address?(address)
      ip = IPAddr.new(address)
      ip.ipv4? && BLOCKED.none? { |range| range.include?(ip) }
    rescue IPAddr::Error
      false
    end
  end
end
