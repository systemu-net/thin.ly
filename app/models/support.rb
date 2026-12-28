# == Schema Information
#
# Table name: supports
#
#  id                         :bigint           not null, primary key
#  amount_cents               :bigint           not null
#  creator_notified_at        :datetime
#  currency                   :string           default("USD"), not null
#  hidden                     :boolean          default(FALSE), not null
#  is_private                 :boolean          default(FALSE), not null
#  message                    :text
#  paid_at                    :datetime
#  platform_fee_cents         :bigint           default(0), not null
#  quantity                   :integer          default(1), not null
#  referrer                   :string
#  replied_at                 :datetime
#  reply                      :text
#  status                     :string           default("pending"), not null
#  supporter_email            :string
#  supporter_name             :string
#  utm                        :jsonb            not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  campaign_channel_id        :bigint
#  click_id                   :bigint
#  link_campaign_id           :bigint
#  link_id                    :bigint
#  post_id                    :bigint
#  profile_id                 :bigint           not null
#  stripe_checkout_session_id :string
#  stripe_payment_intent_id   :string
#  support_page_id            :bigint           not null
#  supporter_user_id          :bigint
#  user_id                    :bigint           not null
#
# Indexes
#
#  index_supports_on_campaign_channel_id             (campaign_channel_id)
#  index_supports_on_click_id                        (click_id)
#  index_supports_on_link_campaign_id                (link_campaign_id)
#  index_supports_on_link_id                         (link_id)
#  index_supports_on_lower_supporter_email           (lower((supporter_email)::text))
#  index_supports_on_post_id                         (post_id)
#  index_supports_on_profile_id                      (profile_id)
#  index_supports_on_stripe_checkout_session_id      (stripe_checkout_session_id) UNIQUE WHERE (stripe_checkout_session_id IS NOT NULL)
#  index_supports_on_stripe_payment_intent_id        (stripe_payment_intent_id)
#  index_supports_on_support_page_id                 (support_page_id)
#  index_supports_on_supporter_user_id               (supporter_user_id)
#  index_supports_on_user_id_and_status_and_paid_at  (user_id,status,paid_at)
#
# Foreign Keys
#
#  fk_rails_...  (campaign_channel_id => campaign_channels.id) ON DELETE => nullify
#  fk_rails_...  (click_id => clicks.id) ON DELETE => nullify
#  fk_rails_...  (link_campaign_id => link_campaigns.id) ON DELETE => nullify
#  fk_rails_...  (link_id => links.id) ON DELETE => nullify
#  fk_rails_...  (post_id => posts.id) ON DELETE => nullify
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#  fk_rails_...  (support_page_id => support_pages.id) ON DELETE => cascade
#  fk_rails_...  (supporter_user_id => users.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id)
#

# One payment from a supporter to a creator.
#
# Written `pending` before the supporter is sent to Stripe; becomes `paid` only
# through #mark_paid!, on what Stripe itself reports. It carries its own
# attribution — the click, link, channel and campaign that brought the
# supporter — which is what lets a creator see which post or channel actually
# earns, and what makes support revenue show up in campaign reports.
class Support < ApplicationRecord
  STATUSES = %w[pending paid failed refunded].freeze
  MIN_AMOUNT_CENTS = 100
  MAX_AMOUNT_CENTS = 200_000
  CONVERSION_EVENT = "support".freeze

  belongs_to :support_page
  belongs_to :profile
  belongs_to :user
  belongs_to :click, optional: true
  belongs_to :link, optional: true
  belongs_to :link_campaign, optional: true
  belongs_to :campaign_channel, optional: true
  # "Support this post": the post the supporter paid from, if any.
  belongs_to :post, optional: true
  # The supporter's own account, when they were signed in (fan accounts).
  belongs_to :supporter_user, class_name: "User", optional: true, inverse_of: :supports_given

  validates :status, inclusion: { in: STATUSES }
  validates :currency, inclusion: { in: LinkCampaign::CURRENCIES }
  validates :amount_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  # The bounds apply to what a supporter may start; a partial refund can later
  # take the kept amount below the minimum.
  validates :amount_cents, numericality: { in: MIN_AMOUNT_CENTS..MAX_AMOUNT_CENTS }, on: :create
  validates :quantity, numericality: { only_integer: true, greater_than: 0 }
  validates :platform_fee_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :supporter_name, length: { maximum: 60 }
  validates :message, length: { maximum: 500 }
  validates :reply, length: { maximum: 500 }
  validates :referrer, length: { maximum: 500 }

  scope :paid, -> { where(status: "paid") }
  # What this person paid for: while signed in, or as a guest with their email
  # once they've shown that email is theirs (User#email_verified?). Without
  # that, anyone could sign up with a guest supporter's address and pass as
  # that creator's supporter, supporters-only comments included.
  scope :by_supporter, lambda { |user|
    by_account = where(supporter_user_id: user.id)
    next by_account unless user.email_verified?

    by_account.or(where("lower(supports.supporter_email) = ?", user.email.to_s.downcase))
  }
  scope :settled, -> { where(status: %w[paid refunded]) }
  scope :newest_first, -> { order(paid_at: :desc, id: :desc) }

  STATUSES.each { |name| define_method("#{name}?") { status == name } }

  # ── Fulfilment ─────────────────────────────────────────────────────────────

  # The ONE way a support becomes paid.
  #
  # `session` is the Checkout Session as Stripe reports it — retrieved by us
  # from the creator's account, or delivered in a signed webhook. Nothing the
  # browser sent is consulted. Safe to call any number of times, from the
  # confirm endpoint and the webhook at once: the row is locked, and a support
  # that is already paid (or refunded) is left exactly as it is.
  #
  # Returns true when the support is paid after the call.
  def mark_paid!(session, refund: nil)
    return false unless session.payment_status == "paid"
    return false unless session.id.present? && session.id == stripe_checkout_session_id
    return false unless session_metadata(session, :support_id).to_s == id.to_s

    became_paid = false
    with_lock do
      if pending? || failed?
        became_paid = true
        attributes = {
          status: "paid",
          paid_at: Time.current,
          supporter_email: session_email(session) || supporter_email,
          stripe_payment_intent_id: session.payment_intent.presence || stripe_payment_intent_id
        }
        # Record what was actually charged — but only when it is in the
        # currency this row was priced in, so the stored amount never silently
        # changes meaning.
        if session.currency.to_s.upcase == currency && session.amount_total.to_i.positive?
          attributes[:amount_cents] = session.amount_total.to_i
        end
        update!(attributes)
      end
      # An early refund must be reflected before crediting or notifying.
      apply_refund!(refund) if refund && refund.payment_intent == stripe_payment_intent_id
    end

    # Outside the lock, and attempted on every call: the conversion is itself
    # idempotent, so a second pass repairs a first one that was interrupted.
    record_conversion if paid?
    notify_creator! if became_paid && paid?
    paid?
  end

  # "Anna supported you": an in-app notice and an email to the creator, once
  # per support however many times the payment is confirmed (the browser and
  # the webhook both do it). Phase 1 of CREATOR_PAGES.md.
  def notify_creator!
    claimed = Support.where(id: id, creator_notified_at: nil).update_all(creator_notified_at: Time.current)
    return false unless claimed == 1

    Notification.deliver!(
      recipient: user, kind: "support.received", subject: self, actor: supporter_user,
      data: { name: display_name, amount_cents: amount_cents, currency: currency, quantity: quantity }
    )
    SupportMailer.with(support_id: id).received.deliver_later if SupportMailer.wanted_by?(user)
    true
  end

  def mark_failed!
    with_lock { update!(status: "failed") if pending? }
  end

  # `charge` is the Stripe::Charge from a signed charge.refunded webhook. A
  # full refund withdraws the support (and its conversion); a partial refund
  # leaves it paid at the amount the creator kept.
  def apply_refund!(charge)
    total = charge.amount.to_i
    refunded_cents = charge.amount_refunded.to_i
    full = charge.refunded == true || (total.positive? && refunded_cents >= total)

    with_lock do
      return true if refunded?
      return false unless paid?

      if full
        update!(status: "refunded")
        support_conversions.delete_all
      elsif charge.currency.to_s.upcase == currency && refunded_cents.positive?
        # amount_refunded is cumulative. An older snapshot cannot add money back.
        kept = total - refunded_cents
        if kept.positive? && kept < amount_cents
          update!(amount_cents: kept)
          support_conversions.update_all(value_cents: kept, updated_at: Time.current)
        end
      end
    end
    true
  end

  # ── Attribution ────────────────────────────────────────────────────────────

  # Where this supporter came from, most specific answer first.
  def source
    if campaign_channel
      { kind: "channel", label: [ campaign_channel.name, link_campaign&.name ].compact_blank.join(" · ") }
    elsif link
      { kind: "link", label: link.title.presence || link.lookup_code }
    elsif utm_source.present?
      { kind: "utm", label: utm_source }
    elsif referrer_host.present?
      { kind: "referrer", label: referrer_host }
    else
      { kind: "direct", label: "Direct" }
    end
  end

  def utm_source
    utm.is_a?(Hash) ? utm["source"].to_s.presence : nil
  end

  def referrer_host
    return nil if referrer.blank?

    URI.parse(referrer).host.to_s.sub(/\Awww\./, "").presence
  rescue URI::InvalidURIError
    nil
  end

  def display_name
    supporter_name.presence || "Someone"
  end

  def conversion_external_id
    "support-#{id}"
  end

  private

  def session_metadata(session, key)
    metadata = session.metadata
    metadata && metadata[key]
  end

  def session_email(session)
    details = session.customer_details
    details && details[:email].to_s.downcase.presence
  end

  # The conversions this support produced. Scoped to `source: "support"`, which
  # only this model can write, so no customer-supplied conversion can ever be
  # mistaken for one of ours.
  def support_conversions
    Conversion.where(source: "support", event_name: CONVERSION_EVENT, external_id: conversion_external_id)
  end

  # Credits the money to the click that brought the supporter, which is what
  # puts support revenue into link, channel and campaign reports.
  def record_conversion
    return unless click

    Conversion.record_for_click!(
      click,
      event_name: CONVERSION_EVENT, value_cents: amount_cents, currency: currency,
      external_id: conversion_external_id, source: "support", occurred_at: paid_at
    )
  rescue StandardError => e
    # Attribution must never undo a payment that Stripe has confirmed.
    Rails.logger.error("[Support #{id}] conversion not recorded: #{e.class}: #{e.message}")
  end
end
