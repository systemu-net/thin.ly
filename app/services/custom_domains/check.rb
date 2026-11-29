module CustomDomains
  # One look at a customer's domain:
  # - Does DNS prove it is theirs?
  # - Does it point at thin.ly?
  # - Is the edge ready with a certificate? (It is asked to get one here.)
  # - Does https://<hostname>/ reach this app with a valid certificate?
  #
  # It records what it saw, so the domain page can explain any problem in plain
  # words. It moves the status, schedules the next look and sends the "live" or
  # "broken" email once. See CUSTOM_DOMAINS.md.
  class Check
    TIMEOUT = 5
    # Looks while waiting for DNS: soon after adding, then less often, for 3 days.
    PENDING_STEPS = [ 1, 2, 5, 10, 30 ].map(&:minutes).freeze
    PENDING_FOR = 72.hours
    LIVE_EVERY = 6.hours
    BROKEN_EVERY = 1.hour
    FAILURES_BEFORE_BROKEN = 2
    # Problems the edge can report while a proven domain waits for its certificate.
    EDGE_PROBLEMS = { elsewhere: "connected_elsewhere", failed: "certificate_failed" }.freeze

    def self.call(domain, resolver: Resolver.new, https: Https.new, edge: Edge.current, now: Time.current)
      new(domain, resolver: resolver, https: https, edge: edge, now: now).call
    end

    def initialize(domain, resolver:, https:, edge:, now:)
      @domain = domain
      @resolver = resolver
      @https = https
      @edge = edge
      @now = now
    end

    def call
      was = domain.status
      seen = look
      apply(seen)
      domain.save!
      notify(was)
      domain
    end

    private

    attr_reader :domain, :resolver, :https, :edge, :now

    def look
      host = domain.hostname
      cname = resolver.cname(host)
      addresses = resolver.addresses(host)
      txt = resolver.txt(domain.txt_name)
      nameservers = resolver.nameservers(registered_domain || host)
      target = CustomDomain.target_host

      token_cname = cname.present? && cname == domain.cname_target
      plain_cname = cname.present? && (cname == target || cname.end_with?(".#{target}"))
      txt_proves = txt.any? { |value| value.strip == domain.txt_value }
      edge_ips = CustomDomain.edge_ips
      a_points = edge_ips.any? && addresses.any? && (addresses - edge_ips).empty?

      owned = token_cname || txt_proves
      pointing = domain.apex? ? a_points : (plain_cname || token_cname || a_points)
      taken = owned && taken_elsewhere?

      seen = {
        owned: owned && !taken, pointing: pointing, secure: false, taken: taken,
        cname: cname, addresses: addresses, txt: txt, nameservers: nameservers,
        provider: Providers.for(nameservers)
      }
      owned && pointing && !taken ? seen.merge(secure_look(host, addresses)) : seen
    end

    # A proven domain: its certificate, then HTTPS end to end.
    def secure_look(host, addresses)
      # A working domain needs nothing from the edge: one HTTPS look settles it.
      was_working = %w[live broken].include?(domain.status)
      return { secure: true } if was_working && https.check(host, addresses).first

      blocked = caa_blocks(host)
      return { certificate: "blocked", caa: blocked } if blocked

      status = edge.prepare(domain, now: now)
      look = { certificate: status.certificate, edge: status.state.to_s, edge_detail: status.detail }.compact
      # A working domain was looked at (and failed) above: don't knock twice.
      look[:secure] = status.ready? && !was_working && https.check(host, addresses).first
      look
    end

    # The CAA record that stops the edge's certificate authority, if there is
    # one: { name:, record_name:, issuers: [...] }. Nothing to check when the
    # edge names no authority.
    def caa_blocks(host)
      allowed = edge.certificate_authorities
      return nil if allowed.empty?

      found = resolver.caa(host, upto: registered_domain || host)
      issuers = found[:records].select { |record| record[:tag] == "issue" }.map { |record| record[:value].split(";").first.to_s.strip.downcase }
      return nil if issuers.empty? || issuers.intersect?(allowed)

      { name: found[:name], record_name: relative_name(found[:name]), issuers: issuers.compact_blank, allow: allowed.first }
    end

    def apply(seen)
      domain.last_checked_at = now
      domain.last_check = seen.merge(problem: problem(seen), checked_at: now.iso8601).deep_stringify_keys
      if seen[:owned] && seen[:pointing]
        domain.owned_at ||= now
        domain.pointed_at ||= now
      end

      if seen[:owned] && seen[:pointing] && seen[:secure]
        domain.live_since = now unless domain.live?
        domain.secured_at ||= now
        domain.status = "live"
        domain.check_failures = 0
      elsif %w[live broken].include?(domain.status)
        # One bad look doesn't take a working domain down; two in a row do.
        domain.check_failures += 1
        domain.status = domain.check_failures >= FAILURES_BEFORE_BROKEN ? "broken" : domain.status
      else
        domain.check_failures += 1
        domain.status = seen[:owned] && seen[:pointing] ? "securing" : "pending"
      end
      domain.next_check_at = next_look
    end

    def next_look
      case domain.status
      when "live" then now + LIVE_EVERY
      when "broken" then now + BROKEN_EVERY
      else
        # A proven domain only waits on thin.ly's side (HTTPS), so it keeps
        # being looked at; an unproven one stops after three days.
        give_up = domain.status == "securing" ? 30.days : PENDING_FOR
        return nil if domain.created_at && domain.created_at < now - give_up

        now + PENDING_STEPS.fetch(domain.check_failures - 1, 1.hour)
      end
    end

    # What's wrong, as a key the page turns into words (nil when nothing is).
    def problem(seen)
      return nil if seen[:owned] && seen[:pointing] && seen[:secure]
      return "taken" if seen[:taken]
      return "certificate_blocked" if seen[:certificate] == "blocked"
      return EDGE_PROBLEMS.fetch(seen[:edge]&.to_sym, "securing") if seen[:owned] && seen[:pointing]
      return "proxied" if seen[:cname].blank? && seen[:addresses].any? && seen[:provider]&.dig(:key) == "cloudflare"
      return "wrong_target" if seen[:cname].present? && !seen[:pointing]
      return "needs_txt" if seen[:pointing] && !seen[:owned]
      return "wrong_address" if seen[:addresses].any? && !seen[:pointing]

      "not_found"
    end

    def taken_elsewhere?
      CustomDomain.where(hostname: domain.hostname).where.not(id: domain.id).where.not(owned_at: nil).exists?
    end

    def registered_domain
      PublicSuffix.domain(domain.hostname, ignore_private: true)
    rescue PublicSuffix::Error
      nil
    end

    # "brand.com" → "@", "go.brand.com" → "go": how a DNS provider names it.
    def relative_name(name)
      registered = registered_domain
      return name if name.blank? || registered.blank?

      name == registered ? "@" : name.delete_suffix(".#{registered}")
    end

    def notify(was)
      if domain.live? && was != "live" && domain.live_notified_at.nil?
        domain.update_columns(live_notified_at: now)
        CustomDomainMailer.with(domain_id: domain.id).live.deliver_later
      elsif domain.status == "broken" && was != "broken" &&
            (domain.broken_notified_at.nil? || (domain.live_since && domain.broken_notified_at < domain.live_since))
        domain.update_columns(broken_notified_at: now)
        CustomDomainMailer.with(domain_id: domain.id).broken.deliver_later
      end
    end
  end
end
