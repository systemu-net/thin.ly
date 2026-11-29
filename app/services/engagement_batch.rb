# PostAccess and PostEngagement for posts from many creators at once: the
# following feed and Saved (phase 4). The viewer's memberships, blocks and
# supports are read once for the whole page, so the page costs the same
# queries whether it shows one creator or ten.
class EngagementBatch
  def initialize(posts, viewer)
    @viewer = viewer
    profile_ids = posts.map(&:profile_id).uniq
    @accesses = {}
    if viewer
      @memberships = Membership.current.includes(:tier).where(member_user_id: viewer.id, profile_id: profile_ids).index_by(&:profile_id)
      @blocked = (Block.where(blocker_id: viewer.id).pluck(:blocked_id) + Block.where(blocked_id: viewer.id).pluck(:blocker_id)).to_set
      @supported = Support.paid.where(profile_id: profile_ids)
                          .where("supports.supporter_user_id = :id OR lower(supports.supporter_email) = :email",
                                 id: viewer.id, email: viewer.email.to_s.downcase)
                          .distinct.pluck(:profile_id).to_set
    else
      @memberships = {}
      @blocked = Set.new
      @supported = Set.new
    end
  end

  def access_for(profile)
    @accesses[profile.id] ||= PostAccess.new(profile, @viewer, membership: @memberships[profile.id])
  end

  def engagement_for(post)
    profile = post.profile
    PostEngagement.new(
      post, @viewer, access: access_for(profile),
      blocked: @viewer.present? && @viewer.id != profile.user_id && @blocked.include?(profile.user_id),
      supporter: @supported.include?(profile.id) || @memberships.key?(profile.id)
    )
  end
end
