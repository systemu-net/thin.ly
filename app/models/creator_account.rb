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

# A creator's own Stripe account, connected to thin.ly (Connect, Standard).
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

  # `account` is the Stripe::Account as Stripe reports it (retrieved by us, or
  # delivered in a signed account.updated webhook).
  def sync_from!(account)
    update!(
      charges_enabled: account.charges_enabled == true,
      payouts_enabled: account.payouts_enabled == true,
      details_submitted: account.details_submitted == true,
      country: account.country.presence,
      default_currency: account.default_currency.to_s.upcase.presence
    )
    self
  end
end
