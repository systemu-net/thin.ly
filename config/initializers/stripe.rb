# thin.ly's key is the global one; LevelCode passes its own per request
# (StripeAccounts). After initialization, because StripeAccounts is app code.
Rails.application.config.after_initialize do
  next if Rails.env.test?

  StripeAccounts.verify!
  Stripe.api_key = StripeAccounts.thinly_key
  Stripe.api_version = "2026-01-28.clover" # Latest stable API version
end
