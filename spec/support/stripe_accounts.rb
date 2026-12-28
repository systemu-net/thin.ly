# Specs never reach Stripe with a real key.
#
# The test environment can see real keys: config/application.yml on a
# developer's machine (Figaro) and the encrypted credentials wherever the master
# key is present. thin.ly's calls never had one in tests (the initializer skips
# the test environment), so an unstubbed call raises "No API key provided"
# without leaving the machine. LevelCode's calls pass a key per request
# (StripeAccounts.levelcode_opts); clearing every Stripe setting here keeps that
# key nil too, so the same holds for them. A spec that needs a setting sets it.
module StripeAccountsSpec
  ENV_NAMES = %w[
    STRIPE_SECRET_KEY STRIPE_WEBHOOK_SIGNING_SECRET
    LEVELCODE_STRIPE_SECRET_KEY LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET
    STRIPE_SPLIT THINLY_BILLING_FROZEN THINLY_NEXT_STRIPE_SECRET_KEY
    STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET SUPPORT_PAYMENTS_ENABLED STRIPE_PORTAL_CONFIGURATION WEBHOOK_BASE_URL
  ].freeze

  # What every LevelCode Stripe call passes as its options in a spec.
  def levelcode_stripe_opts
    StripeAccounts.levelcode_opts
  end
end

RSpec.configure do |config|
  config.include StripeAccountsSpec

  config.around do |example|
    saved = StripeAccountsSpec::ENV_NAMES.to_h { |name| [ name, ENV.delete(name) ] }
    example.run
  ensure
    saved&.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
  end

  config.before do
    allow(StripeAccounts).to receive(:credential).and_return(nil)
  end
end
