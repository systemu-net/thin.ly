# thin.ly Support — creators taking one-time support ("buy me a coffee") on
# their @handle page, paid straight into their own Stripe account.
#
# This module is the single place that answers "is Support switched on?" and
# holds the few facts every part of the feature shares. The work itself lives
# in the classes under it:
#
#   SupportPayments::Onboarding    connecting a creator's Stripe account
#   SupportPayments::Checkout      starting a payment from the public page
#   SupportPayments::Dashboard     the creator's settings, earnings and sources
#   SupportPayments::PublicBlock   what a visitor may see on the profile
#   SupportPayments::WebhookHandler  what Stripe tells us afterwards
module SupportPayments
  # Raised when Stripe cannot be used for this request; callers answer 503.
  class Unavailable < StandardError; end

  DISABLED_MESSAGE = "Support payments are not switched on for this thin.ly server yet.".freeze

  module_function

  # The whole payments surface is off unless the operator has switched it on.
  # With it off nothing is charged, nothing is offered publicly, and no
  # request reaches Stripe.
  def enabled?
    ENV["SUPPORT_PAYMENTS_ENABLED"] == "true" && launch_blocker.nil?
  end

  # Never onboard creators on LevelCode's account. The boot check already
  # verifies the two billing keys and plan signing secrets after the split.
  def launch_blocker
    return "Complete STRIPE_SPLIT first." unless StripeAccounts.split?
    return "Billing is frozen." if StripeAccounts.billing_frozen?
    unless Rails.env.production?
      keys = [ StripeAccounts.thinly_key, StripeAccounts.levelcode_key ]
      unless keys.uniq.size == 2 && keys.all? { |key| StripeAccounts.key_mode(key) == "test" }
        return "Use distinct thin.ly and LevelCode test keys for local creator payments."
      end
    end

    connect_secret_error
  end

  def connect_secret_error
    return "Set STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET." if connect_webhook_secret.blank?
    if [ StripeAccounts.thinly_webhook_secret, StripeAccounts.levelcode_webhook_secret ].include?(connect_webhook_secret)
      return "Use a separate signing secret for connected accounts."
    end

    nil
  end

  # Where supporters and creators are sent back to after Stripe.
  def app_host
    (ENV["SUPPORT_APP_HOST"].presence || ENV["DEV_HOST"]).to_s.chomp("/")
  end

  def connect_webhook_secret
    ENV["STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET"].presence
  end

  # thin.ly's application fee for a payment of `amount_cents` at `bps` basis
  # points (500 = 5%).
  def fee_cents(amount_cents, bps)
    (amount_cents * bps / 10_000.0).round
  end

  # The support page a visitor can actually pay on, or nil. Every condition
  # must hold: the feature is on, the profile is public, the creator has
  # switched their page on, and their Stripe account can take a charge.
  def live_page(profile)
    return nil unless enabled? && profile&.is_public?

    page = profile.support_page
    return nil unless page&.enabled?
    return nil unless profile.user.creator_account&.ready?

    page
  end

  # live_page for many profiles at once (the following feed), keyed by
  # profile id, with the same conditions: two queries however many there are.
  def live_pages(profiles)
    return {} unless enabled?

    shown = profiles.select(&:is_public?)
    return {} if shown.empty?

    pages = SupportPage.where(profile_id: shown.map(&:id), enabled: true).index_by(&:profile_id)
    ready = CreatorAccount.where(user_id: shown.map(&:user_id)).select(&:ready?).to_set(&:user_id)
    shown.each_with_object({}) do |profile, live|
      page = pages[profile.id]
      live[profile.id] = page if page && ready.include?(profile.user_id)
    end
  end

  # Is `url` one of thin.ly's own @handle pages? Decides whether a short link
  # pointing at a profile is given a click id, so support that follows can be
  # credited to it. Runs on the redirect path: one regex and a set lookup.
  def profile_url?(url)
    match = url.to_s.match(%r{\Ahttps?://([^/?#]+)/@}i) or return false

    profile_hosts.include?(match[1].downcase.delete_prefix("www."))
  end

  def profile_hosts
    sources = [ ENV["DEV_HOST"], ENV["SUPPORT_APP_HOST"], ENV["PROFILE_HOST"], Rails.env.production? ? "https://thin.ly" : "http://localhost:4000" ]
    @profile_hosts ||= {}
    @profile_hosts[sources] ||= sources.compact_blank.filter_map { |base| host_with_port(base) }.to_set
  end

  def host_with_port(base)
    uri = URI.parse(base)
    return nil unless uri.is_a?(URI::HTTP) && uri.host

    host = uri.host.downcase.delete_prefix("www.")
    uri.port == uri.default_port ? host : "#{host}:#{uri.port}"
  rescue URI::InvalidURIError
    nil
  end

  def money(cents, currency)
    symbol = CampaignPlanner::CURRENCY_SYMBOLS[currency] || "#{currency} "
    precision = (cents % 100).zero? ? 0 : 2
    "#{symbol}#{ActiveSupport::NumberHelper.number_to_rounded(cents / 100.0, precision: precision, delimiter: ',')}"
  end
end
