# == Schema Information
#
# Table name: api_keys
#
#  id           :bigint           not null, primary key
#  access       :string           default("full"), not null
#  last_used_at :datetime
#  name         :string           not null
#  revoked_at   :datetime
#  token_digest :string           not null
#  token_hint   :string           not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  user_id      :bigint           not null
#
# Indexes
#
#  index_api_keys_on_token_digest  (token_digest) UNIQUE
#  index_api_keys_on_user_id       (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
require "digest"

# A long-lived credential for the public API, the MCP server and the browser
# extension.
#
# Only the SHA-256 digest is stored. The plaintext exists for the length of the
# request that created the key (`#plaintext`) and is shown to the customer
# exactly once; a leaked database cannot be turned back into working keys.
class ApiKey < ApplicationRecord
  PREFIX = "tly_".freeze
  ACCESS = %w[full read].freeze
  SECRET_LENGTH = 40

  belongs_to :user

  validates :name, presence: true, length: { maximum: 60 }
  validates :access, inclusion: { in: ACCESS }
  validates :token_digest, presence: true, uniqueness: true

  scope :active, -> { where(revoked_at: nil) }

  # Present only on the instance returned by .generate!.
  attr_reader :plaintext

  def self.generate!(user:, name:, access: "full")
    token = "#{PREFIX}#{SecureRandom.alphanumeric(SECRET_LENGTH)}"
    key = user.api_keys.create!(
      name: name.to_s.strip.presence || "API key",
      access: access.to_s.presence || "full",
      token_digest: digest(token),
      token_hint: "#{token[0, 8]}…#{token[-4, 4]}"
    )
    key.instance_variable_set(:@plaintext, token)
    key
  end

  def self.digest(token) = Digest::SHA256.hexdigest(token.to_s)

  def self.token?(value) = value.to_s.start_with?(PREFIX)

  # nil for anything that is not a live key.
  def self.authenticate(token)
    return nil unless token?(token)

    active.includes(:user).find_by(token_digest: digest(token))
  end

  def revoked? = revoked_at.present?
  def read_only? = access == "read"

  def revoke!
    update!(revoked_at: Time.current) unless revoked?
  end

  # A write per request would turn every API call into an UPDATE; five-minute
  # resolution is plenty for "when was this key last used?".
  def touch_usage!
    return if last_used_at && last_used_at > 5.minutes.ago

    update_column(:last_used_at, Time.current)
  end
end
