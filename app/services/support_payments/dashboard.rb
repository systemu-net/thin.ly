module SupportPayments
  # Everything the creator's Support screen shows: whether they can take money,
  # what thin.ly charges them, their page settings, what they have earned — and
  # where it came from. That last part is the point of building Support on a
  # link platform: other creator tools can say how much, not which post, link
  # or channel earned it.
  class Dashboard
    MAX_SOURCES = 12

    # Where a supporter came from, column by column in the order #tally reads
    # them: campaign channel, campaign, link, UTM source, referrer host.
    #
    # A support's references are kept clean by foreign keys (ON DELETE
    # nullify). A membership's are plain ids, so they are read through the
    # rows they point at: a member whose link or channel has since been
    # deleted falls through to the next rule, as Support#source would.
    SUPPORT_SOURCE = [
      :campaign_channel_id, :link_campaign_id, :link_id,
      Arel.sql("NULLIF(supports.utm ->> 'source', '')"),
      Arel.sql(
        "CASE WHEN supports.referrer ~ '^https?://' " \
        "THEN regexp_replace(regexp_replace(supports.referrer, '^https?://([^/?#]+).*', '\\1'), '^www\\.', '') " \
        "ELSE NULL END"
      )
    ].freeze
    MEMBER_SOURCE = [
      Arel.sql("campaign_channels.id"), Arel.sql("link_campaigns.id"), Arel.sql("links.id"),
      Arel.sql("NULLIF(memberships.utm ->> 'source', '')"),
      Arel.sql(
        "CASE WHEN memberships.referrer ~ '^https?://' " \
        "THEN regexp_replace(regexp_replace(memberships.referrer, '^https?://([^/?#]+).*', '\\1'), '^www\\.', '') " \
        "ELSE NULL END"
      )
    ].freeze
    MEMBER_JOINS = Arel.sql(
      "LEFT JOIN campaign_channels ON campaign_channels.id = memberships.campaign_channel_id " \
      "LEFT JOIN link_campaigns ON link_campaigns.id = memberships.link_campaign_id " \
      "LEFT JOIN links ON links.id = memberships.link_id"
    )
    # What a membership payment left the creator once refunds are taken off.
    KEPT = Arel.sql("membership_payments.amount_cents - membership_payments.refunded_cents")

    def self.account_block(account)
      return { connected: false } unless account

      {
        connected: true,
        charges_enabled: account.charges_enabled,
        payouts_enabled: account.payouts_enabled,
        details_submitted: account.details_submitted,
        country: account.country,
        ready: account.ready?
      }
    end

    def initialize(user, profile)
      @user = user
      @profile = profile
      @page = profile.support_page || profile.build_support_page
    end

    def as_json(*)
      {
        platform_enabled: SupportPayments.enabled?,
        live: SupportPayments.live_page(@profile).present?,
        account: self.class.account_block(@user.creator_account),
        fee: PlanEntitlements.support_fee(@user),
        page: page_block,
        earnings: earnings,
        sources: sources
      }
    end

    # The top-level figures are one-time support only, as they always were.
    # Members' money is a set of figures of its own (`members`), never added
    # into those: the Earnings page shows the two side by side and their sum.
    def earnings
      paid = @user.supports.paid
      now = Time.current
      last_30_days = ((now - 30.days)..)
      previous_30_days = (now - 60.days)...(now - 30.days)
      {
        total_cents: paid.sum(:amount_cents),
        last_30_days_cents: paid.where(paid_at: last_30_days).sum(:amount_cents),
        previous_30_days_cents: paid.where(paid_at: previous_30_days).sum(:amount_cents),
        supporters_count: paid.count,
        goal_raised_cents: @page.persisted? ? @page.goal_raised_cents : 0,
        members: {
          count: paying_memberships.count,
          paid_cents: paying_memberships.sum(:total_paid_cents),
          last_30_days_cents: member_payments.where(paid_at: last_30_days).sum(KEPT).to_i,
          previous_30_days_cents: member_payments.where(paid_at: previous_30_days).sum(KEPT).to_i
        }
      }
    end

    # Everyone who paid, grouped by where they came from, biggest first: paid
    # one-time support, and members. A member counts as one supporter, at what
    # they have paid and kept so far (renewals add, refunds take away);
    # `members` says how many of a source's supporters are members.
    #
    # Grouped in SQL, then folded by Support#source's own precedence: a
    # campaign channel beats a bare link, which beats a UTM tag, which beats a
    # referrer. A support and a member who came the same way share one row.
    def sources
      buckets = {}
      tally(buckets, support_source_rows)
      tally(buckets, member_source_rows, members: true)

      label(buckets.values)
        .sort_by { |b| [ -b[:amount_cents], -b[:supporters], b[:label].to_s ] }
        .first(MAX_SOURCES)
        .map { |b| b.slice(:kind, :label, :amount_cents, :supporters, :members, :link_id, :campaign_id) }
    end

    private

    def page_block
      {
        enabled: @page.enabled,
        unit_name: @page.unit_name,
        unit_emoji: @page.unit_emoji,
        unit_price_cents: @page.unit_price_cents,
        currency: @page.currency,
        suggested_quantities: @page.suggested_quantities,
        allow_custom_amount: @page.allow_custom_amount,
        headline: @page.headline,
        support_message: @page.support_message,
        thank_you_message: @page.thank_you_message,
        goal_title: @page.goal_title,
        goal_amount_cents: @page.goal_amount_cents,
        show_supporters: @page.show_supporters,
        public_url: @profile.public_url
      }
    end

    # Members who have paid and kept something. A checkout that never went
    # through, or a membership refunded in full, is not a supporter — as a
    # refunded support is not.
    def paying_memberships
      @profile.memberships.where(total_paid_cents: 1..)
    end

    def member_payments
      MembershipPayment.joins(:membership).where(memberships: { profile_id: @profile.id })
    end

    def support_source_rows
      @user.supports.paid
        .group(*SUPPORT_SOURCE)
        .pluck(*SUPPORT_SOURCE, Arel.sql("COALESCE(SUM(supports.amount_cents), 0)"), Arel.sql("COUNT(*)"))
    end

    def member_source_rows
      paying_memberships
        .joins(MEMBER_JOINS)
        .group(*MEMBER_SOURCE)
        .pluck(*MEMBER_SOURCE, Arel.sql("COALESCE(SUM(memberships.total_paid_cents), 0)"), Arel.sql("COUNT(*)"))
    end

    def tally(buckets, rows, members: false)
      rows.each do |channel_id, campaign_id, link_id, utm_source, referrer_host, amount, count|
        key, seed =
          if channel_id
            [ [ "channel", channel_id ], { kind: "channel", channel_id: channel_id, link_id: nil, campaign_id: campaign_id } ]
          elsif link_id
            [ [ "link", link_id ], { kind: "link", link_id: link_id, campaign_id: campaign_id } ]
          elsif utm_source
            [ [ "utm", utm_source ], { kind: "utm", label: utm_source, link_id: nil, campaign_id: nil } ]
          elsif referrer_host
            [ [ "referrer", referrer_host ], { kind: "referrer", label: referrer_host, link_id: nil, campaign_id: nil } ]
          else
            [ [ "direct" ], { kind: "direct", label: "Direct", link_id: nil, campaign_id: nil } ]
          end

        bucket = (buckets[key] ||= seed.merge(amount_cents: 0, supporters: 0, members: 0))
        bucket[:amount_cents] += amount.to_i
        bucket[:supporters] += count.to_i
        bucket[:members] += count.to_i if members
      end
    end

    # Two lookups for the names, however many sources there are.
    def label(buckets)
      channels = CampaignChannel.where(id: buckets.filter_map { |b| b[:channel_id] }).includes(:link_campaign).index_by(&:id)
      links = Link.where(id: buckets.select { |b| b[:kind] == "link" }.map { |b| b[:link_id] }).index_by(&:id)

      buckets.each do |bucket|
        case bucket[:kind]
        when "channel"
          channel = channels[bucket[:channel_id]]
          bucket[:label] = [ channel&.name, channel&.link_campaign&.name ].compact_blank.join(" · ").presence || "Campaign channel"
        when "link"
          link = links[bucket[:link_id]]
          bucket[:label] = link&.title.presence || link&.lookup_code || "Short link"
        end
      end
    end
  end
end
