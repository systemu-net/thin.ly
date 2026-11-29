# Who may like, save or comment on a post, and why not (CREATOR_PAGES.md §11,
# phase 4). One answer for every endpoint and for what the page shows.
#
# Liking, saving and commenting need an account, a post this person can see
# (PostAccess: members-only posts open to members who reach their tier, and to
# the creator), and no block between them and the creator, whichever side made
# it. Comments also follow the post's own setting: everyone, supporters and
# members, or off.
#
# A block reads as "closed", never "blocked", so nobody learns they were
# blocked (ProfileMoreMenu promises "They aren't told").
class PostEngagement
  MESSAGES = {
    "sign_in" => "Sign in first.",
    "locked" => "This post is for members.",
    "closed" => "You can't do that on this post.",
    "off" => "Comments are off for this post.",
    "supporters" => "Only supporters and members can comment on this post."
  }.freeze

  def self.message(rule) = MESSAGES.fetch(rule.to_s, MESSAGES["closed"])

  attr_reader :post, :viewer

  # `blocked:` and `supporter:` when already known (EngagementBatch, for many
  # posts at once); otherwise looked up when first asked.
  def initialize(post, viewer, access: nil, blocked: nil, supporter: nil)
    @post = post
    @profile = post.profile
    @viewer = viewer
    @access = access || PostAccess.new(@profile, viewer)
    @blocked = blocked unless blocked.nil?
    @supporter = supporter unless supporter.nil?
  end

  def owner? = @access.owner?
  def visible? = @access.can_see?(@post)

  def blocked?
    return @blocked if defined?(@blocked)

    @blocked = @viewer.present? && !owner? && Block.between?(@viewer, @profile.user)
  end

  # Why this viewer can't like or save the post: "sign_in", "locked" or
  # "closed"; nil when they can.
  def problem
    return "sign_in" unless @viewer
    return "locked" unless visible?
    return "closed" if blocked?

    nil
  end

  # What the comment box says: "open", or why it's shut ("off", "locked",
  # "sign_in", "closed", "supporters").
  def comment_rule
    return "off" if @post.comments_mode == "off"
    return "locked" unless visible?
    return "sign_in" unless @viewer
    return "closed" if blocked?
    return "supporters" if @post.comments_mode == "supporters" && !owner? && !supporter?

    "open"
  end

  # A current member, or someone who paid a support here: signed in, or
  # earlier as a guest with the email they've since proved is theirs.
  def supporter?
    return false unless @viewer
    return @supporter if defined?(@supporter)

    @supporter = @access.membership.present? ||
                 Support.paid.where(profile_id: @profile.id)
                        .where("supports.supporter_user_id = :id OR lower(supports.supporter_email) = :email",
                               id: @viewer.id, email: @viewer.email.to_s.downcase)
                        .exists?
  end
end
