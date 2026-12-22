# The setup steps at the top of Home: what takes a new creator from an empty
# page to their first supporter (owner, 2026-11-28: the personal page leads,
# and pages that earn are the number to grow — PageMetrics).
#
#   page           a photo of their own, a bio and a link, on a public page
#   support        a Stripe account that can take payments, and Support
#                  switched on (the Earnings page)
#   share          a QR code for the page made with the QR code tool, or a
#                  short link to the page that people opened, or followers or
#                  supporters who found it
#   first_support  a paid support or a membership payment
#
# Every step is done from what the account holds, never from a click on Home.
# While payments are switched off for this server (SupportPayments.enabled?)
# the two payment steps are left out: Home promises no payments then.
class PageSetup
  def self.for(user) = new(user).as_json

  def initialize(user)
    @user = user
    @profile = user.profile
  end

  def as_json(*)
    list = steps
    {
      payments: payments?,
      steps: list,
      done: list.count { |item| item[:done] },
      total: list.size,
      next: list.find { |item| !item[:done] }&.dig(:key),
      page: page,
      stripe: stripe,
      support_on: support_on?,
      share: share,
      supporters: supporters,
      member_payments: member_payments,
      earned_cents: earned_cents,
      currency: profile&.support_page&.currency || "USD"
    }
  end

  def steps
    list = [ step("page", page_done?) ]
    list << step("support", support_done?) if payments?
    list << step("share", share_done?)
    list << step("first_support", paid?) if payments?
    list
  end

  private

  attr_reader :user, :profile

  def step(key, done) = { key: key, done: done ? true : false }

  def payments? = SupportPayments.enabled?

  # ── 1. the page ────────────────────────────────────────────────────────────

  def page
    {
      handle: profile&.handle,
      url: profile&.public_url,
      public: profile&.is_public? || false,
      photo: photo?,
      bio: profile&.bio.present? || false,
      links: links_on_page
    }
  end

  def page_done?
    profile.present? && profile.is_public? && photo? && profile.bio.present? && links_on_page.positive?
  end

  # Every account starts with a generated pattern; a photo counts once they
  # upload one (Api::V1::UsersController#update_avatar).
  def photo? = user.avatar_uploaded_at.present? && user.avatar.present?

  # What a visitor sees: the page's links that show, plus its social links.
  def links_on_page
    @links_on_page ||= if profile
      profile.profile_links.joins(:link).where(visible: true, links: { state: "active" }).count +
        Hash(profile.socials).values.count(&:present?)
    else
      0
    end
  end

  # ── 2. support ─────────────────────────────────────────────────────────────

  def stripe
    account = user.creator_account
    { connected: account.present?, ready: account&.ready? || false }
  end

  def support_on? = profile&.support_page&.enabled || false

  def support_done? = (user.creator_account&.ready? || false) && support_on?

  # ── 3. sharing ─────────────────────────────────────────────────────────────

  def share
    {
      link: share_link&.lookup_code,
      qr: qr_link.present?,
      scans: scans,
      opens: opens,
      followers: profile&.followers_count.to_i
    }
  end

  def share_done?
    qr_link.present? || opens.positive? || profile&.followers_count.to_i.positive? || paid?
  end

  # The account's short links that lead to its page, on any of the hosts the
  # page is served from, with or without a query (campaign links add one).
  def page_links
    @page_links ||= if profile
      user.links.where(shop_listing_id: nil).where("links.original_url ILIKE ?", "%/@#{Link.sanitize_sql_like(profile.handle)}%")
          .select(:id, :lookup_code, :original_url, :state).to_a
          .select { |link| page_url?(link.original_url) }
    else
      []
    end
  end

  def page_url?(url)
    return false unless SupportPayments.profile_url?(url)

    URI.parse(url.to_s.strip).path.to_s.chomp("/").casecmp?("/@#{profile.handle}")
  rescue URI::InvalidURIError
    false
  end

  # The link Home offers for the QR code: one that has a QR code already,
  # else the newest that still works. Nil when Home has to make one.
  def share_link
    @share_link ||= qr_link || active_page_links.max_by(&:id)
  end

  def qr_link
    @qr_link ||= begin
      with_qr = QrCode.where(link_id: active_page_links.map(&:id)).distinct.pluck(:link_id)
      active_page_links.select { |link| with_qr.include?(link.id) }.max_by(&:id)
    end
  end

  def active_page_links = @active_page_links ||= page_links.select { |link| link.state == "active" }

  def scans = @scans ||= QrCode.where(link_id: page_links.map(&:id)).sum(:scans_count).to_i

  def opens
    @opens ||= page_links.empty? ? 0 : Click.where(link_id: page_links.map(&:id), is_bot: [ false, nil ]).count
  end

  # ── 4. the first support ───────────────────────────────────────────────────

  def paid? = supporters.positive? || member_payments.positive?

  def paid_supports = Support.paid.where(user_id: user.id)

  def supporters = @supporters ||= paid_supports.count

  def kept_member_payments
    return MembershipPayment.none unless profile

    MembershipPayment.joins(:membership).where(memberships: { profile_id: profile.id }).where.not(paid_at: nil)
                     .where("membership_payments.amount_cents > membership_payments.refunded_cents")
  end

  def member_payments = @member_payments ||= kept_member_payments.count

  # What the page has taken, kept after refunds. Support keeps to one currency
  # per page (SupportPage#currency_is_settled); a membership paid in another
  # adds in as if it were the same, as in the sales cockpit (PageMetrics).
  def earned_cents
    paid_supports.sum(:amount_cents).to_i +
      kept_member_payments.sum(Arel.sql("membership_payments.amount_cents - membership_payments.refunded_cents")).to_i
  end
end
