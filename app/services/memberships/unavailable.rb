module Memberships
  # Stripe or the creator's page can't take a membership right now; the
  # message is safe to show.
  class Unavailable < StandardError; end
end
