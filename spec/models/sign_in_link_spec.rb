# == Schema Information
#
# Table name: sign_in_links
#
#  id             :bigint           not null, primary key
#  attempts       :integer          default(0), not null
#  attribution    :jsonb
#  code_digest    :string           not null
#  email          :string           not null
#  expires_at     :datetime         not null
#  name           :string
#  requested_ip   :string
#  return_to      :string
#  terms_accepted :boolean          default(FALSE), not null
#  token_digest   :string           not null
#  used_at        :datetime
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  user_id        :bigint
#
# Indexes
#
#  index_sign_in_links_on_email_and_created_at  (email,created_at)
#  index_sign_in_links_on_token_digest          (token_digest) UNIQUE
#  index_sign_in_links_on_user_id               (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
require "rails_helper"

RSpec.describe SignInLink do
  def issue(email = "fan@example.com", **options)
    described_class.issue(email: email, terms_accepted: true, **options)
  end

  it "stores only digests: neither the token nor the code is in the row" do
    link, token, code = issue

    expect(code).to match(/\A\d{6}\z/)
    row = described_class.connection.select_one("SELECT * FROM sign_in_links WHERE id = #{link.id}").values.join(" ")
    expect(row).not_to include(token)
    expect(row).not_to include(code)
  end

  it "normalizes the email and links an existing account" do
    user = create(:user, email: "anna@example.com")

    link, = issue("  Anna@Example.COM ")

    expect(link.email).to eq("anna@example.com")
    expect(link.user).to eq(user)
  end

  it "sends one address at most three emails per 15 minutes" do
    3.times { expect(issue).to be_present }
    expect(issue).to be_nil

    travel 16.minutes do
      expect(issue).to be_present
    end
  end

  describe ".redeem_code" do
    it "accepts the right code once" do
      link, _token, code = issue

      expect(described_class.redeem_code("FAN@example.com", code)).to eq(link)
      expect(described_class.redeem_code("fan@example.com", code)).to be_nil
    end

    it "accepts the code from an earlier email too" do
      _first, _token, first_code = issue
      issue

      expect(described_class.redeem_code("fan@example.com", first_code)).to be_present
    end

    it "burns every live code after five wrong guesses" do
      _link, _token, code = issue
      wrong = code == "000000" ? "111111" : "000000"

      5.times { expect(described_class.redeem_code("fan@example.com", wrong)).to be_nil }

      expect(described_class.redeem_code("fan@example.com", code)).to be_nil
    end

    it "refuses an expired code" do
      _link, _token, code = issue

      travel 16.minutes do
        expect(described_class.redeem_code("fan@example.com", code)).to be_nil
      end
    end

    it "ignores spaces and dashes people type" do
      _link, _token, code = issue

      expect(described_class.redeem_code("fan@example.com", "#{code[0, 3]} - #{code[3, 3]}")).to be_present
    end
  end

  describe ".redeem_token" do
    it "works once" do
      link, token, = issue

      expect(described_class.redeem_token(token)).to eq(link)
      expect(described_class.redeem_token(token)).to be_nil
    end

    it "refuses a made-up token" do
      issue

      expect(described_class.redeem_token("nope")).to be_nil
      expect(described_class.redeem_token("")).to be_nil
    end
  end

  describe ".safe_return_to" do
    it "keeps a path on this site" do
      expect(described_class.safe_return_to("/@maria")).to eq("/@maria")
      expect(described_class.safe_return_to("/@maria?support=1")).to eq("/@maria?support=1")
    end

    it "refuses anything that could leave the site" do
      [ "//evil.com", "https://evil.com", "javascript:alert(1)", "/\\evil.com", "/x\nSet-Cookie: a=b", "@maria", nil ].each do |value|
        expect(described_class.safe_return_to(value)).to be_nil, "#{value.inspect} was kept"
      end
    end
  end
end
