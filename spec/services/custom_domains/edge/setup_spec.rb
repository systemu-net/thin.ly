require "rails_helper"

# The real SDK with stubbed answers: every request is validated against
# CloudFront's API model. Nothing here reaches AWS.
RSpec.describe CustomDomains::Edge::Setup do
  let(:client) { Aws::CloudFront::Client.new(region: "us-east-1", stub_responses: true) }
  let(:arn) { "arn:aws:cloudfront::123456789012:function/thinly-forward-host" }
  let(:summary) do
    { name: "thinly-forward-host", function_config: { comment: "c", runtime: "cloudfront-js-2.0" },
      function_metadata: { function_arn: arn, last_modified_time: Time.current } }
  end
  let(:routing_endpoint) { "d111111abcdef8.cloudfront.net" }
  let(:resolver) do
    Class.new do
      def initialize(cname, caa) = (@cname, @caa = cname, caa)
      def cname(_name) = @cname
      def caa(_name, upto:) = @caa
    end
  end
  let(:dns) { resolver.new(routing_endpoint, { name: nil, records: [] }) }
  let(:setup) { described_class.new(client: client, resolver: dns) }

  def calls = client.api_requests.map { |request| request[:operation_name] }
  def params_of(operation) = client.api_requests.find { |request| request[:operation_name] == operation }[:params]

  # A fresh account: no function, no connection group, no distribution.
  def stub_empty_account
    made = Hash.new(false)
    client.stub_responses(:describe_function, ->(_) { made[:function] ? { etag: "E1", function_summary: summary } : "NoSuchFunctionExists" })
    client.stub_responses(:create_function, ->(_) { made[:function] = true; { etag: "E0", function_summary: summary } })
    client.stub_responses(:get_function, ->(_) { made[:published] ? { function_code: described_class::FUNCTION_CODE } : "NoSuchFunctionExists" })
    client.stub_responses(:publish_function, ->(_) { made[:published] = true; { function_summary: summary } })
    client.stub_responses(:list_connection_groups, { connection_groups: [] })
    client.stub_responses(:create_connection_group, { connection_group: { id: "cg_1", name: described_class::CONNECTION_GROUP_NAME, routing_endpoint: routing_endpoint } })
    client.stub_responses(:list_distributions, { distribution_list: { marker: "", max_items: 100, is_truncated: false, quantity: 0, items: [] } })
    client.stub_responses(:create_distribution, ->(context) { { distribution: distribution(context.params[:distribution_config], "InProgress") } })
  end

  def distribution(config, status)
    { id: "EDIST", arn: "arn:aws:cloudfront::123456789012:distribution/EDIST", status: status, last_modified_time: Time.current,
      in_progress_invalidation_batches: 0, domain_name: "dxyz.cloudfront.net",
      active_trusted_signers: { enabled: false, quantity: 0 }, distribution_config: config }
  end

  it "plans without changing anything" do
    stub_empty_account

    plan = setup.plan(origin: "app.thin.ly")

    expect(plan.join("\n")).to include("Create and publish CloudFront Function thinly-forward-host", "Create connection group", "origin https://app.thin.ly")
    expect(calls).to all(satisfy { |operation| operation.to_s.start_with?("describe_", "list_", "get_") })
  end

  it "makes the function, the connection group and a multi-tenant distribution, wired together" do
    stub_empty_account

    made = setup.apply!(origin: "app.thin.ly")

    expect(made).to eq(distribution_id: "EDIST", connection_group_id: "cg_1", routing_endpoint: routing_endpoint, function_arn: arn)
    expect(params_of(:create_function)).to include(name: "thinly-forward-host", function_code: described_class::FUNCTION_CODE,
                                                   function_config: { comment: a_kind_of(String), runtime: "cloudfront-js-2.0" })
    expect(params_of(:publish_function)).to eq(name: "thinly-forward-host", if_match: "E1")
    expect(params_of(:create_connection_group)).to eq(name: "thinly-customer-domains", ipv_6_enabled: true, enabled: true)

    config = params_of(:create_distribution)[:distribution_config]
    behavior = config[:default_cache_behavior]
    expect(config).to include(connection_mode: "tenant-only", enabled: true, http_version: "http2and3")
    expect(config).not_to include(:aliases, :price_class) # not allowed on multi-tenant distributions
    expect(config[:origins][:items].first).to include(domain_name: "app.thin.ly")
    expect(config[:origins][:items].first[:custom_origin_config]).to include(origin_protocol_policy: "https-only")
    expect(behavior).to include(viewer_protocol_policy: "redirect-to-https",
                                cache_policy_id: described_class::CACHING_DISABLED,
                                origin_request_policy_id: described_class::ALL_VIEWER_EXCEPT_HOST_HEADER)
    expect(behavior[:function_associations][:items]).to eq([ { function_arn: arn, event_type: "viewer-request" } ])
  end

  it "copies Host into x-forwarded-host and nothing else" do
    expect(described_class::FUNCTION_CODE).to include("request.headers['x-forwarded-host'] = { value: request.headers.host.value }")
    expect(described_class::FUNCTION_CODE).not_to match(/fetch|http/i) # functions can't make network calls
  end

  it "finds what an earlier run made instead of making it again" do
    client.stub_responses(:describe_function, { etag: "E1", function_summary: summary })
    client.stub_responses(:get_function, { function_code: described_class::FUNCTION_CODE })
    client.stub_responses(:list_connection_groups, { connection_groups: [ { id: "cg_1", name: described_class::CONNECTION_GROUP_NAME, arn: "a",
                                                                            routing_endpoint: routing_endpoint, created_time: Time.current,
                                                                            last_modified_time: Time.current, etag: "E" } ] })
    client.stub_responses(:list_distributions, { distribution_list: { marker: "", max_items: 100, is_truncated: false, quantity: 1, items: [
      { id: "EDIST", arn: "a", etag: "E", status: "Deployed", last_modified_time: Time.current, domain_name: "dxyz.cloudfront.net",
        aliases: { quantity: 0 }, origins: { quantity: 0, items: [] },
        default_cache_behavior: { target_origin_id: "thinly-app", viewer_protocol_policy: "redirect-to-https" },
        cache_behaviors: { quantity: 0 }, custom_error_responses: { quantity: 0 }, comment: described_class::COMMENT,
        price_class: "PriceClass_All", enabled: true,
        viewer_certificate: {}, restrictions: { geo_restriction: { restriction_type: "none", quantity: 0 } }, web_acl_id: "",
        http_version: "http2and3", is_ipv6_enabled: false, staging: false, connection_mode: "tenant-only" }
    ] } })

    expect(setup.apply!(origin: "app.thin.ly")).to include(distribution_id: "EDIST", connection_group_id: "cg_1")
    expect(calls).not_to include(:create_function, :update_function, :publish_function, :create_connection_group, :create_distribution)
  end

  describe "#doctor" do
    before do
      stub_empty_account
      config = setup.send(:distribution_config, "app.thin.ly", arn)
      client.stub_responses(:get_distribution, { distribution: distribution(config, "Deployed") })
      client.stub_responses(:get_function, { function_code: described_class::FUNCTION_CODE })
      client.stub_responses(:get_connection_group, { connection_group: { id: "cg_1", routing_endpoint: routing_endpoint, enabled: true } })
    end

    it "passes a complete setup, reading only" do
      results = setup.doctor(distribution_id: "EDIST", connection_group_id: "cg_1")

      expect(results.reject(&:first)).to eq([])
      expect(results.size).to be >= 12
      expect(calls).to all(satisfy { |operation| operation.to_s.start_with?("describe_", "list_", "get_") })
    end

    it "says what to fix: missing settings, DNS pointing elsewhere, a CAA record that shuts Amazon out" do
      wrong = resolver.new("old-edge.example.net", { name: "thin.ly", records: [ { tag: "issue", value: "letsencrypt.org" } ] })
      results = described_class.new(client: client, resolver: wrong).doctor(distribution_id: "", connection_group_id: "cg_1")
      problems = results.reject(&:first).map(&:last)

      expect(problems).to include(a_string_including("CUSTOM_DOMAIN_DISTRIBUTION_ID is not set"),
                                  a_string_including("domains.thin.ly CNAME #{routing_endpoint} (now: old-edge.example.net)"),
                                  a_string_including("CAA at thin.ly allows only letsencrypt.org"))
    end
  end
end
