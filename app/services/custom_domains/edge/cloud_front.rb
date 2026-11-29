require "aws-sdk-cloudfront"

module CustomDomains
  module Edge
    # Amazon CloudFront SaaS Manager.
    #
    # thin.ly runs one multi-tenant distribution for customers' domains, made by
    # `bin/rails thinly:custom_domains:edge:setup`. Each proven domain becomes a
    # distribution tenant named "thinly-<token>". CloudFront requests, validates
    # and renews that tenant's certificate itself: it serves the validation token
    # once the domain points at it.
    #
    # AWS trouble never raises out of here. A failed call comes back as a
    # Status, and the next check asks again. CUSTOM_DOMAINS.md, "HTTPS at the
    # edge" and the runbook.
    class CloudFront
      REGION = "us-east-1" # where CloudFront's API is signed
      # Issuers that may sign the certificate (Amazon's ACM). A CAA record has to
      # allow one of them.
      AUTHORITIES = %w[amazon.com amazontrust.com awstrust.com amazonaws.com].freeze
      # Certificate states that won't come right by waiting: ask for a new one.
      DEAD = %w[validation-timed-out failed expired revoked inactive].freeze
      # After the n-th request, wait this long before asking again. After the
      # last one, stop asking: a person should look.
      REQUEST_AGAIN_AFTER = [ 15.minutes, 1.hour, 6.hours, 24.hours ].freeze
      TROUBLE = [ Aws::Errors::ServiceError, Aws::Errors::MissingCredentialsError, Seahorse::Client::NetworkingError ].freeze
      CERTIFICATE_REQUEST = { validation_token_host: "cloudfront" }.freeze

      class << self
        def configured? = distribution_id.present?
        def distribution_id = ENV["CUSTOM_DOMAIN_DISTRIBUTION_ID"].to_s.strip
        def connection_group_id = ENV["CUSTOM_DOMAIN_CONNECTION_GROUP_ID"].to_s.strip.presence
        # One client per process: it keeps the instance role's credentials.
        def client = @client ||= Aws::CloudFront::Client.new(region: REGION)
      end

      def initialize(client: self.class.client, distribution_id: self.class.distribution_id,
                     connection_group_id: self.class.connection_group_id)
        @client = client
        @distribution_id = distribution_id
        @connection_group_id = connection_group_id
      end

      def certificate_authorities = AUTHORITIES
      def tenant_name(domain) = "thinly-#{domain.token}"

      # Make sure the domain has a tenant with a certificate on the way, and say
      # how far it got. Sets edge_* on `domain`; the caller saves it.
      def prepare(domain, now: Time.current)
        response = find(domain.edge_id.presence || tenant_name(domain)) || create(domain, now)
        tenant = response.distribution_tenant
        domain.edge_id = tenant.id
        certificate = certificate_of(tenant.id)

        if DEAD.include?(certificate)
          unless request_again?(domain, now)
            Rails.logger.warn("[CustomDomains] #{domain.hostname}: certificate #{certificate} after #{domain.edge_requests} requests")
            return Status.new(state: :failed, certificate: certificate, detail: "#{domain.edge_requests} certificate requests so far")
          end

          ask_for_certificate(tenant, response.etag, domain, now)
          return Status.new(state: :issuing, certificate: certificate, detail: "asked for a new certificate")
        end

        Status.new(state: certificate == "issued" ? :ready : :issuing, certificate: certificate, detail: nil)
      rescue Aws::CloudFront::Errors::CNAMEAlreadyExists => e
        Status.new(state: :elsewhere, certificate: nil, detail: e.message.truncate(200))
      rescue *TROUBLE => e
        Rails.logger.warn("[CustomDomains] edge trouble for #{domain.hostname}: #{e.class}: #{e.message}")
        Status.new(state: :error, certificate: nil, detail: "#{e.class.name.demodulize}: #{e.message}".truncate(200))
      end

      # Take a removed domain's tenant down. CloudFront deletes only a disabled
      # tenant, so the first call disables it and later calls delete it.
      # Returns :done, or :pending to be called again in a few minutes.
      def release(edge_id)
        response = client.get_distribution_tenant(identifier: edge_id)
        tenant = response.distribution_tenant
        if tenant.enabled
          client.update_distribution_tenant(id: tenant.id, if_match: response.etag, **identity(tenant), enabled: false)
          return :pending
        end

        client.delete_distribution_tenant(id: tenant.id, if_match: response.etag)
        :done
      rescue Aws::CloudFront::Errors::EntityNotFound
        :done
      rescue *TROUBLE => e
        # ResourceNotDisabled (the disable hasn't landed yet), a stale ETag, or AWS trouble.
        Rails.logger.info("[CustomDomains] edge #{edge_id} not removed yet: #{e.class.name.demodulize}")
        :pending
      end

      private

      attr_reader :client

      def find(identifier)
        client.get_distribution_tenant(identifier: identifier)
      rescue Aws::CloudFront::Errors::EntityNotFound
        nil
      end

      def create(domain, now)
        response = client.create_distribution_tenant(
          distribution_id: @distribution_id, name: tenant_name(domain), domains: [ { domain: domain.hostname } ],
          connection_group_id: @connection_group_id, managed_certificate_request: CERTIFICATE_REQUEST, enabled: true
        )
        domain.edge_requested_at = now
        domain.edge_requests += 1
        response
      rescue Aws::CloudFront::Errors::EntityAlreadyExists
        # A check running at the same moment made it first.
        find(tenant_name(domain)) || raise
      end

      def certificate_of(tenant_id)
        client.get_managed_certificate_details(identifier: tenant_id).managed_certificate_details&.certificate_status
      rescue Aws::CloudFront::Errors::EntityNotFound
        nil # only just asked for: nothing on record yet
      end

      def request_again?(domain, now)
        wait = REQUEST_AGAIN_AFTER[domain.edge_requests - 1]
        return false unless wait

        domain.edge_requested_at.nil? || domain.edge_requested_at <= now - wait
      end

      def ask_for_certificate(tenant, etag, domain, now)
        client.update_distribution_tenant(id: tenant.id, if_match: etag, **identity(tenant), enabled: true,
                                          managed_certificate_request: CERTIFICATE_REQUEST)
        domain.edge_requested_at = now
        domain.edge_requests += 1
      end

      # What the tenant already is. It goes back with every change, so nothing
      # is lost whichever way the API treats a field that's left out.
      def identity(tenant)
        {
          distribution_id: tenant.distribution_id,
          connection_group_id: tenant.connection_group_id,
          domains: Array(tenant.domains).map { |item| { domain: item.domain } }
        }.compact_blank
      end
    end
  end
end
