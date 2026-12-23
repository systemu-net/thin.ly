require "rails_helper"

RSpec.describe HandlePolicy do
  describe ".protected_brand" do
    it "returns the registry entry for a canonical key, alias or strict lookalike" do
      microsoft = ProtectedBrand.match("microsoft")
      expect(microsoft).to be_present
      [
        " @MicroSoft ", "msft", "MS.F-T", "microsoft_corp", "m.i-c_rosoft",
        "m1cr0s0ft", "microsoft1", "msft_2026", "m1cr0s0ft-42",
        "official_microsoft", "microsoft.support", "MSFT-helpdesk", "microsoftHQ", "official-msft-support",
        "microsoft-security-2", "microsoft.account-recovery", "verify-microsoft",
        "microsoft.payments", "billing.microsoft", "microsoft-refund",
        "microsoft.uk", "us_msft", "microsoft-support.in"
      ].each do |handle|
        expect(described_class.protected_brand(handle)).to eq(microsoft), handle
      end
    end

    it "recognizes hiring roles, short strict keys and digit-ending names" do
      %w[anthropic-careers anthropic.hiring jobs_anthropic anthropicrecruitment].each do |handle|
        expect(described_class.protected_brand(handle).handle).to eq("anthropic")
      end
      expect(described_class.protected_brand("meta123").handle).to eq("meta")
      expect(described_class.protected_brand("office36542").handle).to eq("office365")
      expect(described_class.protected_brand("paypa1").handle).to eq("paypal")
      expect(described_class.protected_brand("paypal-support").handle).to eq("paypal")
      expect(described_class.protected_brand("ko-fi").handle).to eq("kofi")
    end

    it "matches each digit against the corresponding brand or authority letter independently" do
      %w[1inked1n 1inked1n-42 1inked1n-off1c1a1].each do |handle|
        expect(described_class.protected_brand(handle)).to eq(ProtectedBrand.match("linkedin")), handle
      end
      expect(described_class.protected_brand("off1cial-orac1e")).to eq(ProtectedBrand.match("oracle"))
      expect(described_class.protected_brand("0ff1ce365")).to eq(ProtectedBrand.match("office365"))
      expect(described_class.protected_brand("6oo91e")).to eq(ProtectedBrand.match("google"))
      expect(described_class.protected_brand("iinkedln")).to be_nil
      expect(described_class.protected_brand("1" * 30)).to be_nil
    end

    it "limits ambiguous terms to exact normalized names and authority roles" do
      %w[apple a.p.p.l.e apple_support official.apple line help-line].each do |handle|
        expect(described_class.protected_brand(handle)).to be_present, handle
      end
      %w[apple1 apple_2026 4pple line123 l1ne eu2026 eurika].each do |handle|
        expect(described_class.protected_brand(handle)).to be_nil, handle
      end
    end

    it "keeps regional personal names available" do
      %w[alexa.fr ford-ca chase.uk].each do |handle|
        expect(described_class.protected_brand(handle)).to be_nil
      end
    end

    it "does not infer impersonation from similarity, substrings or unbounded regional codes" do
      %w[metaphor metaus metallic applepie caroline microsofttips microsoft-fans my-microsoft
         ciscott anthropicart microsofft microsoftly].each do |handle|
        expect(described_class.protected_brand(handle)).to be_nil, handle
      end
    end
  end

  describe ".restriction" do
    it "never authorizes a core handle, even if it is enrolled by mistake" do
      admin = double(handle: "admin", id: "admin", claimable?: true)
      allow(ProtectedBrand).to receive(:match).with("admin").and_return(admin)
      expect(described_class.restriction("admin", approved_brand: admin)).to eq(reason: :reserved)
    end
  end

  describe ".generate" do
    it "discards restricted creator and fan stems before adding any suffix" do
      %w[microsoft msft m1crosoft meta123 anthropic-careers google apple admin].each do |base|
        [ true, false ].each do |fan|
          handle = described_class.generate(base, fan: fan)
          expect(handle).to match(/\Amember-[0-9a-f]{12}\z/), base
          expect(described_class.restriction(handle)).to be_nil
        end
      end
    end

    it "checks a truncated stem without scanning an unbounded numeric tail" do
      allow(ProtectedBrand).to receive(:match).and_call_original
      expect(described_class.generate("microsoft" + "1" * 10_000)).to start_with("member-")
      expect(described_class.generate("microsoft" + "." * 11 + "studio", fan: true)).to start_with("member-")
      expect(ProtectedBrand).not_to have_received(:match).with(a_string_matching(/.{31}/))
    end

    it "checks the final fan candidate and retries a taken neutral fallback" do
      create(:user).profile.update!(handle: "member-aaaaaaaaaaaa")
      allow(SecureRandom).to receive(:alphanumeric).with(4).and_return("soft")
      allow(SecureRandom).to receive(:hex).with(6).and_return("aaaaaaaaaaaa", "bbbbbbbbbbbb")
      expect(described_class.generate("micro", fan: true)).to eq("member-bbbbbbbbbbbb")
    end

    it "still numbers an ordinary taken handle" do
      create(:user).profile.update!(handle: "mirabaker")
      expect(described_class.generate("MiraBaker")).to eq("mirabaker1")
    end
  end
end
