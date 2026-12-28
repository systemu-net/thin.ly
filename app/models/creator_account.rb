# == Schema Information
#
# Table name: creator_accounts
#
#  id                             :bigint           not null, primary key
#  charges_enabled                :boolean          default(FALSE), not null
#  country                        :string
#  default_currency               :string
#  details_submitted              :boolean          default(FALSE), not null
#  payouts_enabled                :boolean          default(FALSE), not null
#  created_at                     :datetime         not null
#  updated_at                     :datetime         not null
#  stripe_account_id              :string           not null
#  stripe_portal_configuration_id :string
#  user_id                        :bigint           not null
#
# Indexes
#
#  index_creator_accounts_on_stripe_account_id  (stripe_account_id) UNIQUE
#  index_creator_accounts_on_user_id            (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#

# A creator's own Stripe account, connected to thin.ly with a full Dashboard.
#
# Support payments are charged directly on this account: the creator owns the
# balance, payouts, refunds and disputes. thin.ly never holds the money — it
# receives only its application fee. The three flags are a cached copy of what
# Stripe last said about the account and are refreshed from Stripe, never set
# from a browser.
class CreatorAccount < ApplicationRecord
  belongs_to :user

  validates :user_id, uniqueness: true
  validates :stripe_account_id, presence: true, uniqueness: true

  # Can this account take a payment right now?
  def ready?
    charges_enabled? && details_submitted?
  end

  # Accounts v2 reports capabilities and requirements, not v1's booleans.
  # A hosted return alone says nothing about whether onboarding finished.
  def sync_from_v2!(account)
    merchant = account.dig(:configuration, :merchant)
    active = !account[:closed] && merchant&.dig(:applied) == true
    capabilities = merchant&.dig(:capabilities) || {}
    update!(
      charges_enabled: active && capabilities.dig(:card_payments, :status) == "active",
      payouts_enabled: active && capabilities.dig(:stripe_balance, :payouts, :status) == "active",
      details_submitted: active && capabilities[:card_payments].present? && requirements_met?(account[:requirements]),
      country: account.dig(:identity, :country).presence,
      default_currency: account.dig(:defaults, :currency).to_s.upcase.presence
    )
    self
  end

  # Stripe also sends signed v1 account.updated snapshots for v2 merchants.
  def sync_from!(account)
    requirements = account[:requirements] || {}
    capabilities = account[:capabilities]
    no_details_due = requirements[:currently_due].blank? && requirements[:past_due].blank?
    update!(
      charges_enabled: account[:charges_enabled] == true && (!capabilities || capabilities[:card_payments] == "active"),
      payouts_enabled: account[:payouts_enabled] == true,
      details_submitted: account[:details_submitted] == true && no_details_due,
      country: account[:country].presence,
      default_currency: account[:default_currency].to_s.upcase.presence
    )
    self
  end

  private

  def requirements_met?(requirements)
    return false unless requirements.is_a?(Hash)

    deadline = requirements.dig(:summary, :minimum_deadline)
    return false if deadline && deadline[:status] != "eventually_due"

    Array(requirements[:entries]).all? { |entry| entry.dig(:minimum_deadline, :status) == "eventually_due" }
  end
end
