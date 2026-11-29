# The Links page in one pass. People only: bots and link-preview fetchers are
# left out, the same count Home uses.
#
# For each link on the page it gives:
# - people this week against the week before, day by day;
# - when someone last clicked;
# - what the link has brought in;
# - its campaign and channel;
# - anything that needs a look.
#
# For the account it gives:
# - people this week;
# - the best link;
# - how many links need a look, and why;
# - what the links brought in this week.
#
# "Needs a look" means one of these, each something a customer would want to
# know before a link costs them anything:
# - it ends within a week;
# - it is close to its click limit;
# - it was flagged as unsafe;
# - it is paused or ended, has no backup page, and people were still using it
#   in the last 30 days.
#
# For that last case, recent use is the honest signal. A paused link with no
# backup page sends people to "link not found", and those visits are never
# recorded, so they can't be counted directly.
class LinksOverview
  SOON = 7.days
  RECENT_USE = 30.days
  NEAR_CAP = 0.8

  HUMAN = "(clicks.is_bot = FALSE OR clicks.is_bot IS NULL)".freeze
  USED_RECENTLY = "EXISTS (SELECT 1 FROM clicks WHERE clicks.link_id = links.id AND #{HUMAN} AND clicks.created_at >= :used_since)".freeze
  ENDED = "(links.state = 'expired' OR (links.state = 'active' AND links.expires_at < :now))".freeze

  # Each reason as SQL, for the filter and the counts. #reasons says the same
  # thing in Ruby for the links already loaded; keep the two in step.
  CONDITIONS = {
    "unsafe" => "links.is_safe = FALSE",
    "ends_soon" => "links.state = 'active' AND links.expires_at BETWEEN :now AND :soon",
    "near_cap" => "links.state = 'active' AND links.click_cap IS NOT NULL AND links.clicks_count >= links.click_cap * #{NEAR_CAP}",
    "dead_end" => "((links.state = 'paused' AND COALESCE(links.paused_redirect_url, '') = '') " \
                  "OR (#{ENDED} AND COALESCE(links.expired_redirect_url, '') = '')) AND #{USED_RECENTLY}"
  }.freeze

  def self.binds(now) = { now: now, soon: now + SOON, used_since: now - RECENT_USE }

  # The links of `scope` that need a look — the "Needs a look" filter.
  def self.needing_attention(scope, now: Time.current)
    scope.where(CONDITIONS.values.map { |sql| "(#{sql})" }.join(" OR "), binds(now))
  end

  # `scope` ordered by people in the last 7 days, then newest first.
  def self.order_by_people(scope, direction: "desc", now: Time.current)
    dir = direction.to_s.casecmp?("asc") ? "ASC" : "DESC"
    week = Click.where(HUMAN).where(created_at: (now - 7.days)..now)
                .group(:link_id).select("clicks.link_id, COUNT(*) AS people")
    scope.joins("LEFT JOIN (#{week.to_sql}) AS week_people ON week_people.link_id = links.id")
         .order(Arel.sql("COALESCE(week_people.people, 0) #{dir}, links.created_at DESC"))
  end

  def initialize(user, now: Time.current)
    @user = user
    @now = now
    @today = now.to_date
  end

  # Numbers for the links on one page, keyed by link id. Six queries whatever
  # the page size.
  def for_links(links)
    links = links.to_a
    ids = links.map(&:id)
    return {} if ids.empty?

    week = people.where(link_id: ids, created_at: last_7).group(:link_id).count
    prior = people.where(link_id: ids, created_at: prior_7).group(:link_id).count
    used = people.where(link_id: ids, created_at: (now - RECENT_USE)..now).group(:link_id).count
    daily = people.where(link_id: ids, created_at: (@today - 6).beginning_of_day..now)
                  .group(:link_id, Arel.sql("DATE(clicks.created_at)")).count
                  .transform_keys { |(id, day)| [ id, day.to_date ] }
    last = people.where(link_id: ids).group(:link_id).maximum(:created_at)
    results = results_by_link(ids)

    links.to_h do |link|
      this_week = week[link.id].to_i
      [ link.id, {
        people_7d: this_week,
        people_prior_7d: prior[link.id].to_i,
        change: HonestChange.compare(this_week, prior[link.id].to_i, "last week"),
        daily_people: (0..6).map { |offset| daily[[ link.id, @today - (6 - offset) ]].to_i },
        last_clicked_at: last[link.id]&.iso8601,
        results: results[link.id],
        campaign: campaign_of(link),
        channel: link.campaign_channel && { name: link.campaign_channel.name, kind: link.campaign_channel.kind },
        qr_image_url: link.qr_codes.first&.image_url,
        attention: reasons(link, used[link.id].to_i)
      } ]
    end
  end

  # The account's week, for the strip at the top of the page.
  def summary
    this_week = people.where(created_at: last_7).count
    before = people.where(created_at: prior_7).count
    {
      people_7d: this_week,
      people_prior_7d: before,
      change: HonestChange.compare(this_week, before, "last week"),
      best_link: best_link,
      attention: { count: attention_count, reasons: CONDITIONS.to_h { |key, sql| [ key, user.links.where(sql, binds).count ] } },
      results_7d: results_week,
      tracking: tracking?,
      campaigns: campaigns
    }
  end

  def attention_count
    @attention_count ||= self.class.needing_attention(user.links, now: now).count
  end

  # Why one link needs a look, in words — [] when it doesn't.
  def reasons(link, used_30d)
    list = []
    list << { key: "unsafe", text: "Flagged as unsafe — people see a warning page instead" } if link.is_safe == false
    if link.state == "active" && link.expires_at && link.expires_at.between?(now, now + SOON)
      list << { key: "ends_soon", text: ends_in_words(link.expires_at) }
    end
    if link.state == "active" && link.click_cap.present? && link.clicks_count >= link.click_cap * NEAR_CAP
      list << { key: "near_cap", text: cap_words(link) }
    end
    if used_30d.positive? && dead_end?(link)
      state = link.state == "paused" ? "Paused" : "Ended"
      list << { key: "dead_end", text: "#{state} with no backup page — #{people_words(used_30d)} used it in the last 30 days" }
    end
    list
  end

  private

  attr_reader :user, :now

  def people = @people ||= Click.where(link_id: user.links.select(:id)).where(HUMAN)
  def binds = self.class.binds(now)
  def last_7 = (now - 7.days)..now
  def prior_7 = (now - 14.days)...(now - 7.days)

  def dead_end?(link)
    return link.paused_redirect_url.blank? if link.state == "paused"

    ended = link.state == "expired" || (link.state == "active" && link.expires_at.present? && link.expires_at < now)
    ended && link.expired_redirect_url.blank?
  end

  def best_link
    id, count = people.where(created_at: last_7).group(:link_id)
                      .order(Arel.sql("COUNT(*) DESC, clicks.link_id ASC")).limit(1).count.first
    link = id && user.links.find_by(id: id)
    link && { lookup_code: link.lookup_code, title: title_of(link), people_7d: count }
  end

  def results_by_link(ids)
    Conversion.where(link_id: ids).group(:link_id, :currency)
              .pluck(:link_id, :currency, Arel.sql("COUNT(*)"), Arel.sql("SUM(value_cents)"))
              .group_by(&:first)
              .transform_values { |rows| money_total(rows.map { |(_, currency, n, cents)| [ currency, n, cents ] }) }
  end

  def results_week
    rows = Conversion.joins(:link).where(links: { user_id: user.id }, occurred_at: last_7).group(:currency)
                     .pluck(:currency, Arel.sql("COUNT(*)"), Arel.sql("SUM(conversions.value_cents)"))
    rows.empty? ? { count: 0, value_cents: 0, currency: "USD" } : money_total(rows)
  end

  # [[currency, count, cents], ...] → one total. Several currencies on one
  # account are rare: the one that brought in most is shown, the count covers all.
  def money_total(rows)
    currency, _, cents = rows.max_by { |(_, _, value)| value.to_i }
    { count: rows.sum { |(_, n, _)| n.to_i }, value_cents: cents.to_i, currency: currency }
  end

  # Sales tracking is on when anything was ever recorded, or a guided campaign
  # asks for it (its links hand out click ids).
  def tracking?
    Conversion.joins(:link).where(links: { user_id: user.id }).exists? ||
      user.link_campaigns.guided.where(track_conversions: true).exists?
  end

  # Campaigns that hold links, for the campaign filter. The Default campaign is
  # where unfiled links live; it is not a campaign to the customer.
  def campaigns
    user.link_campaigns.where(default: false).joins(:links).group("link_campaigns.id")
        .order(Arel.sql("link_campaigns.goal IS NULL, link_campaigns.name"))
        .pluck("link_campaigns.id", "link_campaigns.name", "link_campaigns.accent_color", "link_campaigns.goal", Arel.sql("COUNT(links.id)"))
        .map { |id, name, color, goal, n| { id: id, name: name, color: color, guided: goal.present?, links: n } }
  end

  def campaign_of(link)
    campaign = link.link_campaign
    return nil if campaign.nil? || campaign.default?

    { id: campaign.id, name: campaign.name, color: campaign.accent_color, guided: campaign.guided? }
  end

  def title_of(link) = link.title.presence || link.original_url.to_s.sub(%r{\Ahttps?://}, "").first(60)

  def ends_in_words(at)
    days = (at.to_date - @today).to_i
    return "Ends today" if days <= 0
    return "Ends tomorrow" if days == 1

    "Ends in #{days} days"
  end

  def cap_words(link)
    limit = HonestChange.delimited(link.click_cap)
    return "Reached its #{limit}-click limit" if link.clicks_count >= link.click_cap

    "Used #{HonestChange.delimited(link.clicks_count)} of its #{limit}-click limit"
  end

  def people_words(n) = n == 1 ? "1 person" : "#{HonestChange.delimited(n)} people"
end
