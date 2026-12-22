# == Schema Information
#
# Table name: shop_orders
#
#  id                         :bigint           not null, primary key
#  amount_cents               :integer          not null
#  brief                      :text
#  click_uid                  :string
#  currency                   :string           not null
#  delivered_at               :datetime
#  delivery_days              :integer
#  description                :text             not null
#  file_key                   :string
#  filename                   :string
#  guest_email                :string
#  guest_key                  :uuid
#  kind                       :string           not null
#  paid_at                    :datetime
#  platform_fee_cents         :integer          not null
#  refunded_cents             :integer          default(0), not null
#  source_label               :string
#  source_qr                  :boolean          default(FALSE), not null
#  status                     :string           default("pending"), not null
#  title                      :string           not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  buyer_id                   :bigint
#  click_id                   :bigint
#  shop_listing_id            :bigint           not null
#  source_link_id             :bigint
#  stripe_account_id          :string           not null
#  stripe_checkout_session_id :string
#  stripe_payment_intent_id   :string
#
# Indexes
#
#  index_shop_orders_on_buyer_id                    (buyer_id)
#  index_shop_orders_on_file_key                    (file_key) WHERE (file_key IS NOT NULL)
#  index_shop_orders_on_shop_listing_id             (shop_listing_id)
#  index_shop_orders_on_stripe_checkout_session_id  (stripe_checkout_session_id) UNIQUE
#  index_shop_orders_on_stripe_payment_intent_id    (stripe_payment_intent_id) UNIQUE
#  one_active_download_per_buyer                    (buyer_id,shop_listing_id) UNIQUE WHERE (((kind)::text = 'download'::text) AND ((status)::text = ANY ((ARRAY['pending'::character varying, 'delivered'::character varying])::text[])))
#  one_active_guest_checkout                        (shop_listing_id,guest_key) UNIQUE WHERE ((guest_key IS NOT NULL) AND ((status)::text = ANY ((ARRAY['pending'::character varying, 'delivered'::character varying])::text[])))
#
# Foreign Keys
#
#  fk_rails_...  (buyer_id => users.id) ON DELETE => nullify
#  fk_rails_...  (shop_listing_id => shop_listings.id)
#
class ShopOrder < ApplicationRecord
  GUEST_LINK_LIFETIME = 48.hours
  GUEST_LINK_PURPOSE = :shop_guest_download
  belongs_to :shop_listing
  belongs_to :buyer, class_name: "User", optional: true, inverse_of: :purchases
  belongs_to :click, optional: true
  has_one :profile, through: :shop_listing
  scope :settled, -> { where.not(paid_at: nil) }
  scope :guest_downloads, -> { where(kind: "download", buyer_id: nil).where.not(guest_key: nil) }
  scope :redeemable, -> { guest_downloads.settled.where(status: "delivered").where.not(guest_email: nil).where.not(file_key: nil) }
  # Read the order's state at commit, not the last save's changes: the webhook can
  # settle and refund an order in one transaction, and only the refund's changes remain.
  after_update_commit :schedule_attribution
  after_destroy_commit :discard_file

  validates :brief, presence: true, length: { maximum: 2000 }, if: :commission?
  validates :status, inclusion: { in: %w[pending failed paid in_progress delivered refunded] }

  def commission? = kind == "commission"
  def downloadable? = status == "delivered" && file_key.present?

  def details(sales: false)
    row = {
      id: id, listing_id: shop_listing_id, handle: profile.handle, title: title, description: description, kind: kind,
      status: status, amount_cents: amount_cents, refunded_cents: refunded_cents, currency: currency, paid_at: paid_at,
      brief: brief, due_at: paid_at && delivery_days && paid_at + delivery_days.days, delivered_at: delivered_at,
      filename: downloadable? ? filename : nil
    }
    row[:source] = { label: source_label, qr: source_qr } if sales && source_label.present?
    row
  end

  # Only trust the recorded click, never a channel or amount sent by a buyer.
  def resolve_source
    return unless click_uid.present? && !click_id

    arrival = Click.includes(link: :campaign_channel).find_by(uid: click_uid)
    return unless arrival

    self.click_uid = nil
    link = arrival.link
    return unless arrival.is_bot == false && link.user_id == shop_listing.profile.user_id
    return if link.shop_listing_id && link.shop_listing_id != shop_listing_id

    self.click = arrival
    self.source_link_id = link.id
    self.source_label = link.shop_channel || link.campaign_channel&.name || link.title.presence || link.lookup_code
    self.source_qr = arrival.qr_scan?
  end

  # A paid sale still owes attribution while its click waits to be matched, or while
  # the matched click's conversion is missing because writing it failed.
  def attribution_pending?
    return false unless paid_at && status != "refunded"

    (click_uid.present? && !click_id) || conversion_owed?
  end

  def reconcile_source!
    with_lock do
      return unless paid_at && status != "refunded"

      if click_uid && !click_id
        resolve_source
        save! if changed?
      end
      record_conversion if conversion_owed?
    end
  end

  # The return page and Connect webhook can arrive in either order.
  def settle!(session)
    with_lock do
      return unless status == "pending" && session.id.present? && session.id == stripe_checkout_session_id
      return update!(status: "failed") if session.status == "expired"
      return unless session.status == "complete" && session.payment_status == "paid"
      return unless session.amount_total == amount_cents && session.currency.to_s.upcase == currency && session.payment_intent.present?

      now = Time.current
      if guest_key?
        # Delivery always goes to the checkout address, never a client parameter.
        email = StripeFields.value(session, :customer_details, :email).presence || StripeFields.value(session, :customer_email)
        self.guest_email = email.to_s.strip
        unless guest_email.length <= 254 && guest_email.match?(URI::MailTo::EMAIL_REGEXP)
          raise SupportPayments::Unavailable, "Missing guest delivery address for order #{id}"
        end
      end
      resolve_source
      update!(stripe_payment_intent_id: session.payment_intent, paid_at: now,
              status: commission? ? "paid" : "delivered", delivered_at: commission? ? nil : now)
      record_conversion
      ShopMailer.with(order_id: id).sale.deliver_later
      ShopMailer.with(order_id: id).receipt.deliver_later if buyer_id || guest_key?
    end
  end

  def refund!(amount)
    with_lock do
      return unless paid_at && amount > refunded_cents && amount <= amount_cents

      update!(refunded_cents: amount, status: amount == amount_cents ? "refunded" : status)
      rows = Conversion.where(source: "shop", external_id: "shop-#{id}")
      amount == amount_cents ? rows.delete_all : rows.update_all(value_cents: amount_cents - amount, updated_at: Time.current)
    end
  end

  def fulfill!(action, file)
    with_lock do
      raise ShopFile::Invalid, "This commission is no longer open." unless commission? && %w[paid in_progress].include?(status)

      case action
      when "start"
        update!(status: "in_progress")
      when "deliver"
        assign_attributes(status: "delivered", delivered_at: Time.current)
        ShopFile.attach!(self, file)
        ShopMailer.with(order_id: id).delivery.deliver_later if buyer_id
      else
        raise ShopFile::Invalid, "Choose Start or Deliver."
      end
    end
  end

  private

  def schedule_attribution
    ShopAttributionJob.perform_in(20, id) if attribution_pending?
  rescue StandardError => e
    Rails.logger.error("[Shop order #{id}] attribution retry not queued: #{e.class}")
  end

  # Conversion.record_for_click! keys a sale on its link and external id, so a retry
  # can't count it twice.
  def conversion_owed?
    return false unless click_id && click&.link&.user_id == profile.user_id

    !Conversion.exists?(link_id: click.link_id, external_id: "shop-#{id}")
  end

  def discard_file
    ShopFile.discard(file_key)
  rescue StandardError => e
    Rails.logger.warn("[Shop order #{id}] file not removed: #{e.class}")
  end

  def record_conversion
    return unless click && click.link&.user_id == profile.user_id

    # Isolate analytics errors from payment settlement, including database errors.
    Conversion.transaction(requires_new: true) do
      Conversion.record_for_click!(click, event_name: commission? ? "commission" : "download_sale",
        value_cents: amount_cents - refunded_cents, currency: currency, external_id: "shop-#{id}", source: "shop", occurred_at: paid_at)
    end
  rescue StandardError => e
    Rails.logger.error("[Shop order #{id}] conversion not recorded: #{e.class}")
  end
end
