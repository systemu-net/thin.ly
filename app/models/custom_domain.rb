# == Schema Information
#
# Table name: custom_domains
#
#  id                 :bigint           not null, primary key
#  broken_notified_at :datetime
#  check_failures     :integer          default(0), not null
#  default            :boolean          default(FALSE), not null
#  edge_requested_at  :datetime
#  edge_requests      :integer          default(0), not null
#  hostname           :string           not null
#  last_check         :jsonb            not null
#  last_checked_at    :datetime
#  live_notified_at   :datetime
#  live_since         :datetime
#  next_check_at      :datetime
#  not_found_url      :string
#  owned_at           :datetime
#  pointed_at         :datetime
#  root_url           :string
#  secured_at         :datetime
#  status             :string           default("pending"), not null
#  token              :string           not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  edge_id            :string
#  user_id            :bigint           not null
#
# Indexes
#
#  index_custom_domains_on_edge_id               (edge_id) UNIQUE WHERE (edge_id IS NOT NULL)
#  index_custom_domains_on_next_check_at         (next_check_at)
#  index_custom_domains_on_proven_hostname       (hostname) UNIQUE WHERE (owned_at IS NOT NULL)
#  index_custom_domains_on_token                 (token) UNIQUE
#  index_custom_domains_on_user_id               (user_id)
#  index_custom_domains_on_user_id_and_hostname  (user_id,hostname) UNIQUE
#  index_custom_domains_one_default_per_user     (user_id) UNIQUE WHERE "default"
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class CustomDomain < ApplicationRecord
  STATUSES = %w[pending securing live broken].freeze
  SERVING = %w[securing live broken].freeze
  TOKEN_LENGTH = 12
  TOKEN = /\A[a-z0-9]{#{TOKEN_LENGTH}}\z/
  LABEL = /\A(?!-)[a-z0-9-]{1,63}(?<!-)\z/
  # Hosts that are thin.ly's own, or infrastructure, are never a customer's.
  RESERVED = [
    /(\A|\.)thin\.ly\z/, /(\A|\.)levelcode\.ai\z/,
    /(\A|\.)amazonaws\.com\z/, /(\A|\.)cloudfront\.net\z/, /(\A|\.)elasticbeanstalk\.com\z/,
    /(\A|\.)ngrok(-free)?\.(app|io|dev)\z/, /(\A|\.)localhost\z/
  ].freeze
  CACHE_TTL = Rails.env.test? ? 0 : 60 # seconds a process remembers which hosts it serves

  belongs_to :user
  has_many :links, dependent: :nullify

  before_validation :normalize_hostname
  before_validation :assign_token, on: :create

  validates :hostname, presence: true, length: { maximum: 253 }
  validates :hostname, uniqueness: { scope: :user_id, message: "is already on your account" }
  validates :status, inclusion: { in: STATUSES }
  validates :token, format: { with: TOKEN }
  validate :hostname_is_usable
  validate :hostname_free, on: :create
  validate :urls_are_web_addresses

  scope :serving, -> { where(status: SERVING) }
  scope :live, -> { where(status: "live") }

  after_commit :forget_host
  after_destroy_commit :release_edge, if: :edge_id?

  class << self
    # "HTTPS://Go.Brand.com:443/abc" → "go.brand.com"; IDN → punycode.
    def normalize(value)
      host = value.to_s.strip.downcase
      host = host.sub(%r{\A[a-z][a-z0-9+.-]*://}, "")
      host = host.split(%r{[/?#\s]}).first.to_s
      host = host.sub(/:\d+\z/, "").chomp(".")
      host.ascii_only? ? host : Addressable::IDNA.to_ascii(host)
    rescue StandardError
      host
    end

    def enabled? = ENV["CUSTOM_DOMAINS"] != "off"

    # The name customers point their CNAME at; "<token>.<target>" also proves ownership.
    def target_host = ENV.fetch("CUSTOM_DOMAIN_TARGET", "domains.thin.ly").to_s.downcase.chomp(".")

    # Fixed IPs of the edge, for whole (apex) domains that can't use a CNAME.
    def edge_ips = ENV["CUSTOM_DOMAIN_IPS"].to_s.split(",").map(&:strip).reject(&:blank?)

    def reserved?(host)
      host = normalize(host)
      return true if host.blank? || RESERVED.any? { |pattern| pattern.match?(host) } || ip?(host)

      own = ENV["DEV_HOST"].to_s.split("//").last.to_s.split(":").first.to_s.downcase
      own.present? && (host == own || host.end_with?(".#{own}"))
    end

    def ip?(host)
      IPAddr.new(host.to_s.delete_prefix("[").delete_suffix("]"))
      true
    rescue IPAddr::InvalidAddressError, IPAddr::AddressFamilyError
      false
    end

    # Does this process serve short links for `host`? Called on every request
    # (routing, host authorisation), so thin.ly's own hosts answer without a
    # query and the rest are remembered for CACHE_TTL seconds.
    def serves?(host)
      host = normalize(host)
      return false if reserved?(host)
      return serving.exists?(hostname: host) if CACHE_TTL.zero?

      hit = host_cache[host]
      return hit[0] if hit && hit[1] > monotonic_now

      answer = serving.exists?(hostname: host)
      host_cache[host] = [ answer, monotonic_now + CACHE_TTL ]
      answer
    rescue ActiveRecord::ActiveRecordError
      false # no database, no customer domains: fail closed
    end

    def serving_for(host)
      host = normalize(host)
      return nil if reserved?(host)

      serving.find_by(hostname: host)
    rescue ActiveRecord::ActiveRecordError
      nil
    end

    def forget(host) = host_cache.delete(host)

    private

    def host_cache = @host_cache ||= Concurrent::Map.new
    def monotonic_now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def serving? = SERVING.include?(status)
  def live? = status == "live"

  # A whole registered domain (yourbrand.com, yourbrand.co.uk), not a subdomain.
  def apex?
    PublicSuffix.domain(hostname, ignore_private: true) == hostname
  rescue PublicSuffix::Error
    false
  end

  def url_for(code) = "https://#{hostname}/#{code}"
  def cname_target = "#{token}.#{self.class.target_host}"
  def txt_name = "_thinly.#{hostname}"
  def txt_value = "thinly-verify=#{token}"

  # The part of the hostname a DNS provider asks for: "go" for go.yourbrand.com,
  # "@" for the whole domain.
  def record_name
    return "@" if apex?

    registered = PublicSuffix.domain(hostname, ignore_private: true)
    registered ? hostname.delete_suffix(".#{registered}") : hostname
  rescue PublicSuffix::Error
    hostname
  end

  # The records to add, in the order a person adds them.
  def dns_records
    if apex?
      self.class.edge_ips.map { |ip| { type: "A", name: "@", value: ip } } +
        [ { type: "TXT", name: "_thinly", value: txt_value } ]
    else
      [ { type: "CNAME", name: record_name, value: cname_target } ]
    end
  end

  private

  def normalize_hostname
    self.hostname = self.class.normalize(hostname)
  end

  def assign_token
    self.token = SecureRandom.alphanumeric(TOKEN_LENGTH).downcase if token.blank?
  end

  def hostname_is_usable
    return if hostname.blank?

    labels = hostname.split(".")
    if labels.size < 2 || labels.any? { |label| !LABEL.match?(label) } || hostname.include?("*")
      return errors.add(:hostname, "doesn't look like a domain. Try something like go.yourbrand.com")
    end
    if self.class.reserved?(hostname)
      return errors.add(:hostname, "belongs to thin.ly or to internet infrastructure — use a domain you own, like go.yourbrand.com")
    end
    return if !Rails.env.production? && hostname.end_with?(".test") # local and test runs

    registered = PublicSuffix.domain(hostname, ignore_private: true)
    if registered.nil? || !PublicSuffix.valid?(hostname, default_rule: nil)
      errors.add(:hostname, "isn't a domain anyone can register — use your own, like go.yourbrand.com")
    elsif apex? && self.class.edge_ips.empty?
      errors.add(:hostname, "is a whole domain. Use a subdomain such as go.#{hostname} — it needs one DNS record and leaves your website alone")
    end
  rescue PublicSuffix::Error
    errors.add(:hostname, "doesn't look like a domain. Try something like go.yourbrand.com")
  end

  def hostname_free
    return if hostname.blank?

    taken = self.class.where(hostname: hostname).where.not(owned_at: nil).where.not(user_id: user_id).exists?
    errors.add(:hostname, "is already connected to another thin.ly account. If it's yours, write to support@thin.ly") if taken
  end

  def urls_are_web_addresses
    { root_url: root_url, not_found_url: not_found_url }.each do |field, value|
      next if value.blank?

      uri = URI.parse(value)
      errors.add(field, "must be a full web address, like https://yourbrand.com") unless uri.is_a?(URI::HTTP) && uri.host.present?
    rescue URI::InvalidURIError
      errors.add(field, "must be a full web address, like https://yourbrand.com")
    end
  end

  def forget_host
    self.class.forget(hostname)
    self.class.forget(hostname_before_last_save) if hostname_before_last_save
  end

  # The edge keeps one tenant per domain (CustomDomains::Edge). A removed
  # domain's tenant comes down in the background: disabled first, then deleted.
  def release_edge
    CustomDomainEdgeReleaseJob.perform_async(edge_id)
  end
end
