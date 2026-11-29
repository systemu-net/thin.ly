require "rails_helper"

RSpec.describe CustomDomains::Check do
  let(:now) { Time.zone.parse("2026-11-27 10:00") }
  let(:user) { create(:user) }
  # Created before the mailbox is cleared (a new account mails the operators)
  # and before any rival claim, as in life.
  let!(:domain) { CustomDomain.create!(user: user, hostname: "go.brand.com", created_at: now) }

  # DNS as a hash: { "go.brand.com" => { cname:, a: [], txt: [], ns: [], caa: [] } }.
  let(:fake_resolver) do
    Class.new do
      def initialize(records) = @records = records
      def cname(name) = @records.dig(name, :cname).to_s
      def addresses(name) = Array(@records.dig(name, :a))
      def txt(name) = Array(@records.dig(name, :txt))
      def nameservers(name) = Array(@records.dig(name, :ns))

      def caa(name, upto: name)
        labels = name.split(".")
        names = labels.each_index.map { |i| labels.drop(i).join(".") }
        names = names.take(names.index(upto).to_i + 1)
        found = names.find { |candidate| @records.dig(candidate, :caa).present? }
        found ? { name: found, records: @records.dig(found, :caa) } : { name: nil, records: [] }
      end
    end
  end
  let(:https_ok) { Struct.new(:ok) { def check(*) = [ ok, ok ? "ok" : "no answer" ] } }

  def check(records, https: true, at: now)
    described_class.call(domain, resolver: fake_resolver.new(records), https: https_ok.new(https), now: at)
  end

  def pointing = { "go.brand.com" => { cname: domain.cname_target, a: [ "203.0.113.5" ] } }

  before { ActionMailer::Base.deliveries.clear }

  it "goes live in one look when the CNAME carries the token and HTTPS answers, and says so once" do
    check(pointing)

    expect(domain.reload).to have_attributes(status: "live", owned_at: now, pointed_at: now, secured_at: now, live_since: now,
                                             check_failures: 0, next_check_at: now + 6.hours)
    expect(domain.last_check).to include("owned" => true, "pointing" => true, "secure" => true, "problem" => nil)
    expect(ActionMailer::Base.deliveries.map(&:subject)).to eq([ "go.brand.com is live — your links carry your name now" ])

    check(pointing, at: now + 6.hours)
    expect(ActionMailer::Base.deliveries.size).to eq(1)
  end

  it "waits on HTTPS once DNS is right, and keeps looking" do
    check(pointing, https: false)

    expect(domain.reload).to have_attributes(status: "securing", next_check_at: now + 1.minute)
    expect(domain.last_check["problem"]).to eq("securing")
    expect(CustomDomain.serves?("go.brand.com")).to be(true)
  end

  it "looks again sooner rather than later while DNS isn't there, and stops after three days" do
    check({})
    expect(domain.reload).to have_attributes(status: "pending", next_check_at: now + 1.minute)
    expect(domain.last_check["problem"]).to eq("not_found")

    check({}, at: now + 1.minute)
    expect(domain.reload.next_check_at).to eq(now + 3.minutes)

    check({}, at: now + 73.hours)
    expect(domain.reload.next_check_at).to be_nil
  end

  it "asks for the TXT record when a plain CNAME points but doesn't prove ownership" do
    check({ "go.brand.com" => { cname: "domains.thin.ly", a: [ "203.0.113.5" ] } })
    expect(domain.reload).to have_attributes(status: "pending", owned_at: nil)
    expect(domain.last_check["problem"]).to eq("needs_txt")

    check({ "go.brand.com" => { cname: "domains.thin.ly", a: [ "203.0.113.5" ] }, "_thinly.go.brand.com" => { txt: [ domain.txt_value ] } })
    expect(domain.reload.status).to eq("live")
  end

  it "says when the record points somewhere else" do
    check({ "go.brand.com" => { cname: "brand.netlify.app", a: [ "198.51.100.7" ] } })
    expect(domain.reload.last_check["problem"]).to eq("wrong_target")
  end

  it "spots Cloudflare's proxy hiding the record and names the provider" do
    check({ "go.brand.com" => { a: [ "104.21.3.4" ] }, "brand.com" => { ns: %w[ada.ns.cloudflare.com bob.ns.cloudflare.com] } })

    expect(domain.reload.last_check["problem"]).to eq("proxied")
    expect(domain.last_check["provider"]).to include("name" => "Cloudflare")
  end

  it "doesn't take a live domain down on one bad look, marks it broken on two, and writes once" do
    check(pointing)
    ActionMailer::Base.deliveries.clear

    check({}, at: now + 6.hours)
    expect(domain.reload.status).to eq("live")

    check({}, at: now + 12.hours)
    expect(domain.reload).to have_attributes(status: "broken", next_check_at: now + 13.hours)
    expect(ActionMailer::Base.deliveries.map(&:subject)).to eq([ "go.brand.com stopped pointing to thin.ly" ])

    check(pointing, at: now + 13.hours)
    expect(domain.reload).to have_attributes(status: "live", check_failures: 0)
  end

  it "won't hand a domain to a second account once someone proved it" do
    CustomDomain.create!(user: create(:user), hostname: "go.brand.com").update_columns(owned_at: now, status: "live")

    check(pointing)
    expect(domain.reload).to have_attributes(status: "pending", owned_at: nil)
    expect(domain.last_check["problem"]).to eq("taken")
  end

  it "proves a whole domain with A records to the edge and a TXT record" do
    allow(CustomDomain).to receive(:edge_ips).and_return([ "203.0.113.10" ])
    apex = CustomDomain.create!(user: user, hostname: "brand.com")

    described_class.call(apex, resolver: fake_resolver.new("brand.com" => { a: [ "203.0.113.10" ] }, "_thinly.brand.com" => { txt: [ apex.txt_value ] }),
                               https: https_ok.new(true), now: now)
    expect(apex.reload.status).to eq("live")
  end

  describe "with an edge that issues certificates (CloudFront)" do
    let(:fake_edge) do
      Class.new do
        attr_reader :prepared

        def initialize(state, certificate = nil)
          @state = state
          @certificate = certificate
          @prepared = 0
        end

        def certificate_authorities = CustomDomains::Edge::CloudFront::AUTHORITIES

        def prepare(domain, now:)
          @prepared += 1
          domain.edge_id ||= "dt_1"
          CustomDomains::Edge::Status.new(state: @state, certificate: @certificate, detail: nil)
        end
      end
    end
    let(:probe) do
      Class.new do
        attr_reader :calls

        def initialize(ok)
          @ok = ok
          @calls = 0
        end

        def check(*)
          @calls += 1
          [ @ok, @ok ? "ok" : "no answer" ]
        end
      end
    end

    def look(records, edge:, https: probe.new(true), at: now)
      described_class.call(domain, resolver: fake_resolver.new(records), https: https, edge: edge, now: at)
    end

    it "asks the edge for a certificate once DNS proves the domain, and doesn't knock on HTTPS meanwhile" do
      https = probe.new(true)
      look(pointing, edge: fake_edge.new(:issuing, "pending-validation"), https: https)

      expect(domain.reload).to have_attributes(status: "securing", edge_id: "dt_1", next_check_at: now + 1.minute)
      expect(domain.last_check).to include("certificate" => "pending-validation", "edge" => "issuing", "problem" => "securing")
      expect(https.calls).to eq(0)
    end

    it "never asks the edge for a domain DNS hasn't proven" do
      edge = fake_edge.new(:ready, "issued")
      look({ "go.brand.com" => { cname: "domains.thin.ly", a: [ "203.0.113.5" ] } }, edge: edge)

      expect(edge.prepared).to eq(0)
      expect(domain.reload).to have_attributes(status: "pending", edge_id: nil)
    end

    it "goes live once the certificate is issued and HTTPS answers" do
      look(pointing, edge: fake_edge.new(:ready, "issued"))
      expect(domain.reload).to have_attributes(status: "live", secured_at: now)
    end

    it "explains a certificate that failed and a name still attached elsewhere" do
      look(pointing, edge: fake_edge.new(:failed, "failed"))
      expect(domain.reload.last_check["problem"]).to eq("certificate_failed")

      look(pointing, edge: fake_edge.new(:elsewhere), at: now + 1.minute)
      expect(domain.reload.last_check["problem"]).to eq("connected_elsewhere")

      look(pointing, edge: fake_edge.new(:error), at: now + 3.minutes)
      expect(domain.reload.last_check["problem"]).to eq("securing")
    end

    it "asks for the CAA record that lets Amazon issue, without spending a certificate request" do
      edge = fake_edge.new(:ready, "issued")
      blocked = pointing.merge("brand.com" => { caa: [ { tag: "issue", value: "letsencrypt.org" }, { tag: "iodef", value: "mailto:it@brand.com" } ] })
      look(blocked, edge: edge)

      expect(domain.reload).to have_attributes(status: "securing")
      expect(domain.last_check).to include("problem" => "certificate_blocked", "certificate" => "blocked")
      expect(domain.last_check["caa"]).to eq("name" => "brand.com", "record_name" => "@", "issuers" => [ "letsencrypt.org" ], "allow" => "amazon.com")
      expect(edge.prepared).to eq(0)

      allowed = pointing.merge("brand.com" => { caa: [ { tag: "issue", value: "letsencrypt.org" }, { tag: "issue", value: "amazon.com; validationmethods=http-01" } ] })
      look(allowed, edge: edge, at: now + 1.minute)
      expect(domain.reload.status).to eq("live")
    end

    it "reads a CAA record that allows nobody as blocking too" do
      look(pointing.merge("brand.com" => { caa: [ { tag: "issue", value: ";" } ] }), edge: fake_edge.new(:ready, "issued"))
      expect(domain.reload.last_check).to include("problem" => "certificate_blocked")
      expect(domain.last_check["caa"]["issuers"]).to eq([])
    end

    it "leaves a working domain to one HTTPS look, and asks the edge only when that fails" do
      look(pointing, edge: fake_edge.new(:ready, "issued"))
      edge = fake_edge.new(:issuing, "expired")

      https = probe.new(true)
      look(pointing, edge: edge, https: https, at: now + 6.hours)
      expect([ edge.prepared, https.calls ]).to eq([ 0, 1 ])

      failing = probe.new(false)
      look(pointing, edge: edge, https: failing, at: now + 12.hours)
      expect([ edge.prepared, failing.calls ]).to eq([ 1, 1 ])
      expect(domain.reload).to have_attributes(status: "live", check_failures: 1)
    end
  end

  describe CustomDomains::Resolver do
    it "climbs from the name to its registered domain for the CAA records that decide" do
      resolver = described_class.new
      caa = Resolv::DNS::Resource::IN::CAA
      allow(resolver).to receive(:query) do |name, type|
        type == caa && name == "brand.com" ? [ caa.new(0, "issue", "letsencrypt.org") ] : []
      end

      expect(resolver.caa("go.brand.com", upto: "brand.com")).to eq(name: "brand.com", records: [ { tag: "issue", value: "letsencrypt.org" } ])
      expect(resolver.caa("go.other.com", upto: "other.com")).to eq(name: nil, records: [])
      expect(resolver).not_to have_received(:query).with("com", anything)
    end
  end

  describe CustomDomainEdgeReleaseJob do
    it "is enqueued when a domain with a tenant is removed, and only then" do
      Sidekiq::Testing.fake! do
        described_class.clear
        domain.update!(edge_id: "dt_1")
        expect { domain.destroy }.to change(described_class.jobs, :size).by(1)
        expect(described_class.jobs.last["args"]).to eq([ "dt_1" ])

        CustomDomain.create!(user: user, hostname: "go.plain.com").destroy
        expect(described_class.jobs.size).to eq(1)
      end
    end

    it "books the next step until the edge is done, and stops after three hours of tries" do
      edge = instance_double(CustomDomains::Edge::Unmanaged)
      allow(CustomDomains::Edge).to receive(:current).and_return(edge)
      allow(edge).to receive(:release).and_return(:pending, :done)
      allow(described_class).to receive(:perform_in)

      described_class.new.perform("dt_1")
      expect(described_class).to have_received(:perform_in).with(5.minutes, "dt_1", 2)

      described_class.new.perform("dt_1", 2)
      expect(described_class).to have_received(:perform_in).once

      allow(edge).to receive(:release).and_return(:pending)
      described_class.new.perform("dt_1", described_class::TRIES)
      expect(described_class).to have_received(:perform_in).once
    end
  end

  describe CustomDomains::Https do
    it "only ever connects to public addresses" do
      https = described_class.new
      expect(%w[10.0.0.8 127.0.0.1 169.254.169.254 100.64.1.1 192.168.1.1 0.0.0.0 ::1].map { |ip| https.public_address?(ip) }).to all(be(false))
      expect(https.public_address?("203.0.113.5")).to be(true)
      expect(https.check("go.brand.com", [ "169.254.169.254" ])).to eq([ false, "no public address" ])
    end
  end

  describe CustomDomainsCheckJob do
    it "looks only at domains that are due" do
      due = CustomDomain.create!(user: user, hostname: "go.due.com", next_check_at: 1.minute.ago)
      later = CustomDomain.create!(user: user, hostname: "go.later.com", next_check_at: 1.hour.from_now)
      allow(CustomDomains::Check).to receive(:call)

      described_class.new.perform

      expect(CustomDomains::Check).to have_received(:call).with(due)
      expect(CustomDomains::Check).not_to have_received(:call).with(later)
    end
  end
end
