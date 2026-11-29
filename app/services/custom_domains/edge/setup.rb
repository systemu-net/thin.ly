require "aws-sdk-cloudfront"

module CustomDomains
  module Edge
    # The one-time AWS setup behind customers' own domains, and a read-only
    # health check of it. Run it from a laptop with an AWS profile that may
    # manage CloudFront, never from the app:
    #
    #   ORIGIN=app.thin.ly bin/rails thinly:custom_domains:edge:setup            # shows the plan
    #   ORIGIN=app.thin.ly CONFIRM=1 bin/rails thinly:custom_domains:edge:setup  # makes it
    #   bin/rails thinly:custom_domains:edge:doctor
    #
    # Running it again is safe: it finds what it made before by name and fixes
    # only what differs. CUSTOM_DOMAINS.md, "Production runbook".
    class Setup
      FUNCTION_NAME = "thinly-forward-host".freeze
      CONNECTION_GROUP_NAME = "thinly-customer-domains".freeze
      COMMENT = "thin.ly customers' own domains (CUSTOM_DOMAINS.md)".freeze
      ORIGIN_ID = "thinly-app".freeze
      # AWS managed policies (the same ids in every account).
      CACHING_DISABLED = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad".freeze # every click reaches the app
      ALL_VIEWER_EXCEPT_HOST_HEADER = "b689b0a8-53d0-40ab-baf2-68738e2966ac".freeze # plus location and device headers
      # CloudFront swaps Host for the origin's name (the origin's certificate is
      # thin.ly's), so the customer's name travels in x-forwarded-host.
      FUNCTION_CODE = <<~JS.freeze
        // thin.ly customer domains: CloudFront sends Host = the origin's name,
        // so pass the visitor's domain on for the app to route by.
        function handler(event) {
          var request = event.request;
          request.headers['x-forwarded-host'] = { value: request.headers.host.value };
          return request;
        }
      JS
      FUNCTION_CONFIG = { comment: "Copies Host to x-forwarded-host for thin.ly", runtime: "cloudfront-js-2.0" }.freeze

      def self.client
        profile = ENV["AWS_PROFILE"].presence
        # A named profile beats the AWS keys a local .env may carry (for S3).
        options = profile ? { credentials: Aws::SharedCredentials.new(profile_name: profile) } : {}
        Aws::CloudFront::Client.new(region: CloudFront::REGION, **options)
      end

      def initialize(client: self.class.client, resolver: Resolver.new)
        @client = client
        @resolver = resolver
      end

      # What setup would do, in order, changing nothing.
      def plan(origin:)
        function = describe_function("DEVELOPMENT")
        group = find_connection_group
        distribution = find_distribution
        [
          function ? "Keep CloudFront Function #{FUNCTION_NAME}#{' (update its code)' if code_at('DEVELOPMENT') != FUNCTION_CODE}" :
                     "Create and publish CloudFront Function #{FUNCTION_NAME} (cloudfront-js-2.0): Host → x-forwarded-host",
          group ? "Keep connection group #{group.name} (#{group.routing_endpoint})" :
                  "Create connection group #{CONNECTION_GROUP_NAME}, IPv6 on (its routing endpoint is what *.#{CustomDomain.target_host} points at)",
          distribution ? "Keep multi-tenant distribution #{distribution.id}" :
                         "Create a multi-tenant distribution: origin https://#{origin} (HTTPS only, TLS 1.2), " \
                         "caching off, all viewer headers except Host, the function on viewer requests, HTTP→HTTPS, HTTP/2 and 3"
        ]
      end

      # Make whatever is missing. Returns the values the app and DNS need.
      def apply!(origin:)
        function_arn = ensure_function
        group = find_connection_group || client.create_connection_group(name: CONNECTION_GROUP_NAME, ipv_6_enabled: true, enabled: true).connection_group
        distribution = find_distribution || client.create_distribution(distribution_config: distribution_config(origin, function_arn)).distribution
        { distribution_id: distribution.id, connection_group_id: group.id, routing_endpoint: group.routing_endpoint, function_arn: function_arn }
      end

      # Read-only: is everything in place? [[ok, line], ...]
      def doctor(distribution_id: CloudFront.distribution_id, connection_group_id: CloudFront.connection_group_id,
                 target: CustomDomain.target_host)
        results = []
        results << [ distribution_id.present?, "CUSTOM_DOMAIN_DISTRIBUTION_ID is #{distribution_id.presence || 'not set — the app treats customer domains as unmanaged'}" ]
        results << [ CustomDomain.enabled?, "CUSTOM_DOMAINS is #{CustomDomain.enabled? ? 'on' : 'off — customers see "being switched on"'}" ]
        results.concat(distribution_checks(distribution_id)) if distribution_id.present?
        results.concat(function_checks)
        endpoint = routing_endpoint(connection_group_id, results)
        results.concat(dns_checks(target, endpoint)) if endpoint
        results
      end

      private

      attr_reader :client, :resolver

      def describe_function(stage)
        client.describe_function(name: FUNCTION_NAME, stage: stage)
      rescue Aws::CloudFront::Errors::NoSuchFunctionExists
        nil
      end

      def code_at(stage)
        code = client.get_function(name: FUNCTION_NAME, stage: stage).function_code
        code.respond_to?(:read) ? code.read : code.to_s
      rescue Aws::CloudFront::Errors::NoSuchFunctionExists
        nil
      end

      # Created, updated if its code drifted, and published. Returns the LIVE ARN.
      def ensure_function
        draft = describe_function("DEVELOPMENT")
        if draft.nil?
          client.create_function(name: FUNCTION_NAME, function_config: FUNCTION_CONFIG, function_code: FUNCTION_CODE)
        elsif code_at("DEVELOPMENT") != FUNCTION_CODE
          client.update_function(name: FUNCTION_NAME, if_match: draft.etag, function_config: FUNCTION_CONFIG, function_code: FUNCTION_CODE)
        end
        if code_at("LIVE") != FUNCTION_CODE
          # A fresh ETag: update_function's answer doesn't carry a usable one.
          client.publish_function(name: FUNCTION_NAME, if_match: describe_function("DEVELOPMENT").etag)
        end
        describe_function("LIVE").function_summary.function_metadata.function_arn
      end

      def find_connection_group
        each_page(:list_connection_groups, :connection_groups) { |group| return group if group.name == CONNECTION_GROUP_NAME }
        nil
      end

      def find_distribution
        marker = nil
        loop do
          list = client.list_distributions(marker: marker).distribution_list
          found = Array(list.items).find { |item| item.connection_mode == "tenant-only" && item.comment == COMMENT }
          return found if found
          return nil unless list.is_truncated

          marker = list.next_marker
        end
      end

      def each_page(operation, collection)
        marker = nil
        loop do
          page = client.public_send(operation, marker: marker)
          Array(page.public_send(collection)).each { |item| yield item }
          marker = page.next_marker
          break if marker.blank?
        end
      end

      def distribution_config(origin, function_arn)
        {
          caller_reference: "thinly-customer-domains-#{Time.current.to_i}",
          comment: COMMENT,
          enabled: true,
          connection_mode: "tenant-only",
          http_version: "http2and3",
          origins: {
            quantity: 1,
            items: [ {
              id: ORIGIN_ID, domain_name: origin,
              custom_origin_config: {
                http_port: 80, https_port: 443, origin_protocol_policy: "https-only",
                origin_ssl_protocols: { quantity: 1, items: [ "TLSv1.2" ] },
                origin_read_timeout: 30, origin_keepalive_timeout: 5
              }
            } ]
          },
          default_cache_behavior: {
            target_origin_id: ORIGIN_ID,
            viewer_protocol_policy: "redirect-to-https",
            compress: true,
            allowed_methods: { quantity: 2, items: %w[GET HEAD], cached_methods: { quantity: 2, items: %w[GET HEAD] } },
            cache_policy_id: CACHING_DISABLED,
            origin_request_policy_id: ALL_VIEWER_EXCEPT_HOST_HEADER,
            function_associations: { quantity: 1, items: [ { function_arn: function_arn, event_type: "viewer-request" } ] }
          }
        }
      end

      def distribution_checks(id)
        distribution = client.get_distribution(id: id).distribution
        config = distribution.distribution_config
        behavior = config.default_cache_behavior
        origin = Array(config.origins&.items).first
        function = Array(behavior.function_associations&.items).find { |item| item.event_type == "viewer-request" }
        [
          [ config.connection_mode == "tenant-only", "distribution #{id} is multi-tenant (connection mode #{config.connection_mode.inspect})" ],
          [ config.enabled && distribution.status == "Deployed", "distribution is #{config.enabled ? 'enabled' : 'disabled'} and #{distribution.status}" ],
          [ behavior.cache_policy_id == CACHING_DISABLED, "caching is off, so every click reaches the app" ],
          [ behavior.origin_request_policy_id == ALL_VIEWER_EXCEPT_HOST_HEADER, "viewer headers except Host go to the app, with country and device" ],
          [ function&.function_arn.to_s.end_with?(":function/#{FUNCTION_NAME}"), "#{FUNCTION_NAME} runs on viewer requests" ],
          [ origin&.custom_origin_config&.origin_protocol_policy == "https-only", "the origin #{origin&.domain_name} is reached over HTTPS only" ]
        ]
      rescue Aws::CloudFront::Errors::NoSuchDistribution
        [ [ false, "distribution #{id} doesn't exist — run edge:setup and copy its id" ] ]
      end

      def function_checks
        live = code_at("LIVE")
        [ [ live == FUNCTION_CODE, live ? "#{FUNCTION_NAME} is published with the expected code" : "#{FUNCTION_NAME} isn't published — run edge:setup" ] ]
      end

      def routing_endpoint(connection_group_id, results)
        group = connection_group_id ? client.get_connection_group(identifier: connection_group_id).connection_group : find_connection_group
        unless group
          results << [ false, "no connection group #{CONNECTION_GROUP_NAME} — run edge:setup, then set CUSTOM_DOMAIN_CONNECTION_GROUP_ID" ]
          return nil
        end
        results << [ connection_group_id.present?, "CUSTOM_DOMAIN_CONNECTION_GROUP_ID is #{connection_group_id || "not set — set it to #{group.id}"}" ]
        results << [ group.enabled != false, "connection group #{group.id} answers at #{group.routing_endpoint}" ]
        group.routing_endpoint
      rescue Aws::CloudFront::Errors::EntityNotFound
        results << [ false, "connection group #{connection_group_id} doesn't exist" ]
        nil
      end

      # Customers' records point at <token>.<target>; the wildcard sends those on
      # to CloudFront. No CAA record on the way may shut Amazon out.
      def dns_checks(target, endpoint)
        sample = "doctor-check.#{target}"
        bare = resolver.cname(target)
        wildcard = resolver.cname(sample)
        caa = resolver.caa(sample, upto: PublicSuffix.domain(target, ignore_private: true) || target)
        issuers = caa[:records].select { |record| record[:tag] == "issue" }.map { |record| record[:value].split(";").first.to_s.strip.downcase }
        [
          [ bare == endpoint, "#{target} CNAME #{endpoint} (now: #{bare.presence || 'missing'})" ],
          [ wildcard == endpoint, "*.#{target} CNAME #{endpoint} (now: #{wildcard.presence || 'missing'})" ],
          [ issuers.empty? || issuers.intersect?(CloudFront::AUTHORITIES),
            issuers.empty? ? "no CAA record shuts Amazon's certificates out under #{target}" : "CAA at #{caa[:name]} allows only #{issuers.join(', ')} — add 0 issue \"amazon.com\"" ]
        ]
      end
    end
  end
end
