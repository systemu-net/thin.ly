# "Give $10, get $10": a customer shares their link (or their page's "Create
# your own" link carries it); when someone who signed up through it makes their
# first payment, both get $10 of credit on their thin.ly bill.
#
# The credit is a Stripe customer balance, so Stripe takes it off the next
# invoice by itself — and a referrer still on Free keeps it for the day they
# upgrade. Referred customers stay longer (about 18% less churn in published
# research), which is the retention half of the loop.
#
# Guards: only a real first payment counts (not a signup), a person cannot refer
# themselves, the thin.ly sales team's links are credited in the cockpit rather
# than paid out, and one referrer earns at most 12 credits a year.
module Referrals
  CREDIT_CENTS = 1_000
  YEARLY_CAP = 12
  REWARDED = "referral.rewarded".freeze   # on the referrer
  WELCOMED = "referral.welcome_credit".freeze # on the new customer
  REF_HANDLE_SQL = "LOWER(users.signup_attribution -> 'params' ->> 'ref')".freeze
  REF_PROFILE_SQL = "users.signup_attribution -> 'referral_profile_id'".freeze

  module_function

  def link_for(user)
    handle = user.profile&.handle
    handle ? "#{SalesMessages.app_origin}/register?ref=#{handle.downcase}" : nil
  end

  # Run before changing the handle, in the same transaction. Only the server
  # writes this top-level key. JSON null freezes an unowned address; a missing
  # key (SQL NULL) still resolves by handle until its first rename.
  def preserve_for_rename!(profile, new_handle)
    handles = [ profile.handle.downcase, HandlePolicy.normalize(new_handle) ]
    return if handles.first == handles.last

    User.where("#{REF_HANDLE_SQL} IN (?) AND #{REF_PROFILE_SQL} IS NULL", handles).update_all(<<~SQL.squish)
      signup_attribution = signup_attribution || jsonb_build_object(
        'referral_profile_id', (SELECT id FROM profiles WHERE LOWER(profiles.handle) = #{REF_HANDLE_SQL})
      )
    SQL
  end

  def summary(user, now: Time.current)
    profile = user.profile
    # Creators who joined through them; a fan counts once they make a page.
    referred = if profile
      User.creators.where(
        "#{REF_PROFILE_SQL} = ?::jsonb OR (#{REF_PROFILE_SQL} IS NULL AND #{REF_HANDLE_SQL} = ?)",
        profile.id.to_json, profile.handle.downcase
      )
    else
      User.none
    end
    earned = AccountEvent.named(REWARDED).where(user: user)
    this_year = earned.where(occurred_at: (now - 1.year)..now).count
    {
      # The sales team's own links are credited in the cockpit, not paid out.
      link: user.staff? ? nil : link_for(user),
      credit_cents: CREDIT_CENTS,
      friends_signed_up: referred.count,
      friends_paying: Subscription.paying.where(user_id: referred.select(:id)).distinct.count(:user_id),
      earned_cents: earned.count * CREDIT_CENTS,
      rewards_left_this_year: [ YEARLY_CAP - this_year, 0 ].max
    }
  end

  # Called with the ledger line of a customer's first payment ("mrr.new").
  def on_first_payment!(event, now: Time.current)
    return unless event&.name == AccountEvent::MRR_NEW && event.user

    customer = event.user
    referrer = referrer_of(customer)
    return unless referrer
    return if AccountEvent.named(WELCOMED).where(user: customer).exists?

    capped = AccountEvent.named(REWARDED).where(user: referrer, occurred_at: (now - 1.year)..now).count >= YEARLY_CAP
    # A credit is recorded and announced only once it is on someone's bill.
    if credit!(customer, "Welcome credit: you joined thin.ly through @#{referrer.profile.handle}")
      AccountEvent.record!(user: customer, name: WELCOMED, properties: { referrer_id: referrer.id, credit_cents: CREDIT_CENTS })
      ReferralMailer.with(user: customer, referrer: referrer).welcome_credit.deliver_later
    end

    return if capped
    return unless credit!(referrer, "Referral credit: @#{customer.profile&.handle || "a friend"} joined thin.ly")

    AccountEvent.record!(user: referrer, name: REWARDED, properties: { referee_id: customer.id, credit_cents: CREDIT_CENTS })
    ReferralMailer.with(user: referrer, friend: customer).rewarded.deliver_later
  rescue Stripe::StripeError => e
    Rails.logger.error("[Referrals] credit not applied for event #{event&.id}: #{e.class}: #{e.message}")
  end

  # A customer referrer, from the new customer's signup attribution. Staff are
  # left out: their signups are credited to them in the sales cockpit instead.
  def referrer_of(customer)
    ref = SignupAttribution.ref_of(customer)
    return nil if ref.blank?

    profile = if customer.signup_attribution.key?("referral_profile_id")
      id = customer.signup_attribution["referral_profile_id"]
      return nil unless id.is_a?(Integer)

      Profile.includes(:user).find_by(id: id)
    else
      Profile.includes(:user).find_by("LOWER(handle) = ?", ref.downcase)
    end
    referrer = profile&.user
    return nil if referrer.nil? || referrer.id == customer.id || referrer.staff?

    referrer
  end

  # Puts the credit on the person's thin.ly customer, making one if they have
  # none yet: a LevelCode signup has none until they need one, and after the
  # split the stored customer may be LevelCode's. Returns whether it was
  # credited; a fan buys nothing and gets no customer.
  def credit!(user, description)
    customer_id = StripeAccounts.ensure_thinly_customer!(user)
    return false if customer_id.blank?

    Stripe::Customer.create_balance_transaction(customer_id, { amount: -CREDIT_CENTS, currency: "usd", description: description })
    true
  end
end
