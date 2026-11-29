require "resolv"

module CustomDomains
  # DNS answers as public resolvers see them, not as this machine's cache does.
  # Every method returns plain values ("" / []) and never raises: a domain whose
  # DNS doesn't answer is simply "not found yet".
  class Resolver
    PUBLIC = %w[1.1.1.1 8.8.8.8].freeze

    def initialize(nameservers: PUBLIC, timeout: Check::TIMEOUT)
      @nameservers = nameservers
      @timeout = timeout
    end

    # The CNAME target, lowercase without the trailing dot ("" when none).
    def cname(name)
      record = query(name, Resolv::DNS::Resource::IN::CNAME).first
      record ? record.name.to_s.downcase.chomp(".") : ""
    end

    # IPv4 addresses, following CNAMEs.
    def addresses(name)
      query(name, Resolv::DNS::Resource::IN::A).map { |record| record.address.to_s }.uniq
    end

    def txt(name)
      query(name, Resolv::DNS::Resource::IN::TXT).map { |record| record.strings.join }
    end

    def nameservers(name)
      query(name, Resolv::DNS::Resource::IN::NS).map { |record| record.name.to_s.downcase.chomp(".") }
    end

    # The CAA records that decide who may issue a certificate for `name`: the
    # first set found climbing from the name up to `upto`, its registered domain
    # (RFC 8659). The public resolver follows CNAMEs on the way.
    # { name: "brand.com", records: [ { tag: "issue", value: "letsencrypt.org" } ] }
    def caa(name, upto: name)
      current = name
      loop do
        records = query(current, Resolv::DNS::Resource::IN::CAA).map { |record| { tag: record.tag.to_s.downcase, value: record.value.to_s } }
        return { name: current, records: records } if records.any?
        break if current == upto || !current.include?(".")

        current = current.split(".", 2).last
      end
      { name: nil, records: [] }
    end

    private

    def query(name, type)
      Resolv::DNS.open(nameserver: @nameservers) do |dns|
        dns.timeouts = @timeout
        dns.getresources(name, type)
      end
    rescue StandardError
      []
    end
  end
end
