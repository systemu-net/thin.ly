# Who may see a members-only post (CREATOR_PAGES.md §1, phase 3): its
# creator, and members whose membership reaches the post's tier. Everyone
# else sees the blurred placeholder and how to join. One query per request,
# however many posts are shown.
class PostAccess
  # `membership:` when it's already known (EngagementBatch reads everyone's
  # in one query); otherwise looked up once, when first asked.
  def initialize(profile, viewer, membership: :unknown)
    @profile = profile
    @viewer = viewer
    @membership = membership unless membership == :unknown
  end

  def owner? = @viewer.present? && @viewer.id == @profile.user_id

  def membership
    return @membership if defined?(@membership)

    @membership = @viewer && @profile.memberships.current.includes(:tier).find_by(member_user_id: @viewer.id)
  end

  def can_see?(post)
    return true unless post.members_only?

    owner? || membership&.unlocks?(post) || false
  end

  # What it takes to see a locked post: its tier; for a tier since retired,
  # the cheapest one that still reaches it; for "all members", the cheapest.
  def offer_for(post, support:)
    return unless support && @profile.members_enabled?

    floor = post.min_tier
    tier =
      if floor&.active? then floor
      elsif floor then active_tiers.select { |t| t.monthly_cents >= floor.monthly_cents }.min_by(&:monthly_cents)
      else active_tiers.min_by(&:monthly_cents)
      end
    if tier
      { tier_id: tier.id, name: tier.name, price_cents: tier.price_cents, currency: tier.currency, interval: tier.interval, benefits: tier.benefits }
    elsif !floor
      # A creator taking monthly support needn't have named tiers.
      { tier_id: nil, name: "Monthly supporter", price_cents: support.fetch(:unit_price_cents),
        currency: support.fetch(:currency), interval: "month", benefits: [] }
    end
  end

  private

  def active_tiers
    @active_tiers ||= begin
      tiers = @profile.membership_tiers
      tiers.loaded? ? tiers.select(&:active?) : tiers.active.to_a
    end
  end
end
