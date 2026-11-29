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
require "rails_helper"

RSpec.describe CustomDomain, type: :model do
  let(:user) { create(:user) }

  def with_env(values)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:fetch).and_call_original
    values.each do |key, value|
      allow(ENV).to receive(:[]).with(key).and_return(value)
      allow(ENV).to receive(:fetch).with(key, anything).and_return(value)
    end
  end

  def domain(hostname, owner: user, **attributes)
    described_class.new(user: owner, hostname: hostname, **attributes)
  end

  describe "hostnames" do
    it "accepts what people paste: a URL, capitals, a port, a trailing dot, an international name" do
      expect(described_class.normalize("HTTPS://Go.Brand.com:443/spring?x=1")).to eq("go.brand.com")
      expect(described_class.normalize(" go.brand.com. ")).to eq("go.brand.com")
      expect(described_class.normalize("go.bücher.de")).to eq("go.xn--bcher-kva.de")
    end

    it "gives a subdomain one CNAME that both points and proves ownership" do
      record = domain("go.brand.com")
      expect(record).to be_valid
      expect(record.apex?).to be(false)
      expect(record.token).to match(/\A[a-z0-9]{12}\z/)
      expect(record.dns_records).to eq([ { type: "CNAME", name: "go", value: "#{record.token}.domains.thin.ly" } ])
    end

    it "names the record for multi-part endings too" do
      expect(domain("links.brand.co.uk").record_name).to eq("links")
    end

    it "turns a whole domain away until the edge has fixed IPs, then asks for A + TXT" do
      expect(domain("brand.com")).not_to be_valid
      expect(domain("brand.com").tap(&:valid?).errors[:hostname].first).to include("go.brand.com")

      with_env("CUSTOM_DOMAIN_IPS" => "203.0.113.10, 203.0.113.11")
      apex = domain("brand.com")
      expect(apex).to be_valid
      expect(apex.dns_records).to eq([
        { type: "A", name: "@", value: "203.0.113.10" },
        { type: "A", name: "@", value: "203.0.113.11" },
        { type: "TXT", name: "_thinly", value: "thinly-verify=#{apex.token}" }
      ])
    end

    it "refuses thin.ly's own hosts, infrastructure, addresses and shared endings" do
      %w[thin.ly links.thin.ly levelcode.ai x.cloudfront.net 203.0.113.9 localhost co.uk go.brand.notatld brand -bad-.com].each do |host|
        expect(domain(host)).not_to be_valid, "#{host} should be refused"
      end
    end

    it "lets the real owner win: a pending claim elsewhere doesn't block, a proven one does" do
      rival = create(:user)
      described_class.create!(user: rival, hostname: "go.brand.com")
      expect(domain("go.brand.com")).to be_valid

      described_class.where(user: rival).update_all(owned_at: Time.current, status: "live")
      expect(domain("go.brand.com").tap(&:valid?).errors[:hostname].first).to include("another thin.ly account")
    end

    it "won't add the same domain twice to one account" do
      described_class.create!(user: user, hostname: "go.brand.com")
      expect(domain("go.brand.com")).not_to be_valid
    end

    it "wants full web addresses for where the bare domain and mistyped links go" do
      expect(domain("go.brand.com", root_url: "brand.com")).not_to be_valid
      expect(domain("go.brand.com", root_url: "https://brand.com", not_found_url: "https://brand.com/404")).to be_valid
    end
  end

  describe ".serves?" do
    it "serves proven domains only, and never thin.ly's own hosts" do
      record = described_class.create!(user: user, hostname: "go.brand.com")
      expect(described_class.serves?("go.brand.com")).to be(false)

      record.update!(status: "securing", owned_at: Time.current)
      expect(described_class.serves?("GO.Brand.com")).to be(true)
      expect(described_class.serving_for("go.brand.com")).to eq(record)
      expect(described_class.serves?("thin.ly")).to be(false)
      expect(described_class.serves?("localhost")).to be(false)
    end
  end

  describe "links on a domain" do
    let(:paying) { paying_customer(plan: "creator") }
    let!(:own) { described_class.create!(user: paying, hostname: "go.brand.com", status: "live", owned_at: Time.current, default: true) }

    it "puts new links on the default live domain and shows them with it" do
      link = paying.links.create!(original_url: "https://brand.com/spring")
      expect(link.custom_domain).to eq(own)
      expect(link.shortened_url).to eq("https://go.brand.com/#{link.lookup_code}")
      expect(link.thinly_url).to end_with("/#{link.lookup_code}")
    end

    it "keeps a link on thin.ly when asked to" do
      link = paying.links.create!(original_url: "https://brand.com/spring", use_default_domain: false)
      expect(link.custom_domain).to be_nil
    end

    it "falls back to thin.ly on screen while the domain is broken" do
      link = paying.links.create!(original_url: "https://brand.com/spring")
      own.update!(status: "broken")
      expect(link.reload.shortened_url).to eq(link.thinly_url)
    end

    it "doesn't give new links a domain on Free, and refuses someone else's domain" do
      free = create(:user)
      described_class.create!(user: free, hostname: "go.free.com", status: "live", owned_at: Time.current, default: true)
      expect(free.links.create!(original_url: "https://free.com").custom_domain).to be_nil

      stolen = free.links.new(original_url: "https://free.com", custom_domain: own)
      expect(stolen).not_to be_valid
      expect(stolen.errors[:custom_domain]).to be_present
    end
  end

  it "counts against the plan's domain limit" do
    expect(PlanEntitlements.limit(user, :custom_domains)).to eq(0)
    expect(PlanEntitlements.first_tier_with(:custom_domains)).to eq("creator")
    described_class.create!(user: user, hostname: "go.brand.com")
    expect(PlanEntitlements.used(user, :custom_domains)).to eq(1)
  end
end
