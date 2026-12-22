# A sale is a paid order, not a client-reported conversion. The denominator
# only exists for product links: other links can land anywhere on the profile.
class ShopReport
  PERIODS = { "7" => 7.days, "30" => 30.days, "all" => nil }.freeze

  def initialize(listings, period)
    @listings = listings
    @since = PERIODS.fetch(period)&.ago
    @rows = {}
  end

  def call
    links = Link.where(shop_listing_id: @listings.select(:id)).pluck(:id, :shop_channel).to_h
    links.each_value { |name| row("channel", name) }

    clicks = Click.human_traffic.where(link_id: links.keys)
    clicks = clicks.where(created_at: @since..) if @since
    clicks.group(:link_id, Arel.sql("COALESCE(source = 'qr', false)")).count.each do |(id, qr), count|
      row("channel", links.fetch(id))[qr ? :scans : :clicks] += count
    end

    orders = ShopOrder.settled.where(shop_listing_id: @listings.select(:id)).where("amount_cents > refunded_cents")
    orders = orders.where(paid_at: @since..) if @since
    keys = %i[source_link_id source_label source_qr]
    orders.group(*keys).pluck(*keys, Arel.sql("COUNT(*)"), Arel.sql("SUM(amount_cents - refunded_cents)")).each do |id, label, qr, count, cents|
      source = if links.key?(id)
        row("channel", links.fetch(id))
      elsif label.present?
        row("other", label)
      else
        row("unattributed", "Unattributed")
      end
      source[qr ? :qr_sales : :sales] += count
      source[qr ? :qr_cents : :revenue_cents] += cents.to_i
    end

    @rows.values.sort_by { |r| [ -r[:revenue_cents] - r[:qr_cents], -r[:scans] - r[:clicks], r[:name] ] }
  end

  private

  def row(kind, name)
    @rows[[ kind, name.downcase ]] ||= {
      name: name, kind: kind, clicks: 0, scans: 0, sales: 0, qr_sales: 0, revenue_cents: 0, qr_cents: 0
    }
  end
end
