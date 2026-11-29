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
class SignInLink < ApplicationRecord
  LIFETIME = 15.minutes
  # Wrong codes allowed across an email's live links before they are all burned.
  MAX_ATTEMPTS = 5
  # Emails one address can be sent per LIFETIME window.
  PER_EMAIL = 3
  CODE_LENGTH = 6

  belongs_to :user, optional: true

  validates :email, presence: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :name, length: { maximum: 60 }

  scope :live, -> { where(used_at: nil).where("expires_at > ?", Time.current) }

  class << self
    def normalize_email(value) = value.to_s.strip.downcase

    def digest(value)
      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, value.to_s)
    end

    # => [ link, token, code ], or nil when this address was sent PER_EMAIL
    # emails in the last LIFETIME (the caller still answers "check your email").
    def issue(email:, ip: nil, name: nil, return_to: nil, attribution: nil, terms_accepted: false)
      email = normalize_email(email)
      return nil if where(email: email).where("created_at > ?", LIFETIME.ago).count >= PER_EMAIL

      token = SecureRandom.urlsafe_base64(32)
      code = SecureRandom.random_number(10**CODE_LENGTH).to_s.rjust(CODE_LENGTH, "0")
      link = create!(
        email: email, user: User.find_by(email: email),
        token_digest: digest(token), code_digest: code_digest(email, code),
        expires_at: LIFETIME.from_now,
        name: name.to_s.squish.first(60).presence,
        return_to: safe_return_to(return_to),
        attribution: attribution.presence,
        terms_accepted: ActiveModel::Type::Boolean.new.cast(terms_accepted) == true,
        requested_ip: ip
      )
      [ link, token, code ]
    end

    # The emailed link. => the link, now used, or nil.
    def redeem_token(token)
      return nil if token.blank? || token.to_s.length > 100

      claim(live.find_by(token_digest: digest(token)))
    end

    # The emailed code, typed on the page they came from. Any live code for
    # the address works (they may have asked twice); every wrong guess counts
    # against all of them. => the link, now used, or nil.
    def redeem_code(email, code)
      email = normalize_email(email)
      code = code.to_s.gsub(/\D/, "")
      links = live.where(email: email).order(created_at: :desc).to_a
      return nil if links.empty?

      expected = code_digest(email, code)
      match = code.length == CODE_LENGTH && links.find { |link| ActiveSupport::SecurityUtils.secure_compare(link.code_digest, expected) }
      return claim(match) if match

      links.each(&:count_failed_attempt!)
      nil
    end

    # Only a path on this site: "/@maria". Never "//evil.com" or "https://…".
    def safe_return_to(value)
      path = value.to_s
      return nil unless path.start_with?("/") && !path.start_with?("//") && path.length <= 300
      return nil if path.match?(/[\\\s<>"']/) || path.match?(/[[:cntrl:]]/)

      path
    end

    private

    def code_digest(email, code) = digest("#{email}:#{code}")

    # Exactly once, even when two requests race: only the one that flips
    # used_at gets the link back.
    def claim(link)
      return nil unless link

      claimed = where(id: link.id, used_at: nil).where("expires_at > ?", Time.current)
                .update_all(used_at: Time.current, updated_at: Time.current)
      claimed == 1 ? link.reload : nil
    end
  end

  def count_failed_attempt!
    increment!(:attempts)
    update_columns(expires_at: Time.current) if attempts >= MAX_ATTEMPTS
  end
end
