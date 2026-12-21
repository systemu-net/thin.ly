# While thin.ly's subscriptions move to its own Stripe account (the cutover in
# DEPLOY_CHECKLIST.md §J), anything that would change billing waits:
# THINLY_BILLING_FROZEN=true makes these answer "try again in a few minutes".
module ThinlyBillingFreeze
  extend ActiveSupport::Concern

  private

  def refuse_while_billing_frozen
    return unless StripeAccounts.billing_frozen?

    render json: { error: StripeAccounts::FROZEN_MESSAGE, message: StripeAccounts::FROZEN_MESSAGE, code: "billing_frozen" },
           status: :service_unavailable
  end
end
