# == Schema Information
#
# Table name: posts
#
#  id                       :bigint           not null, primary key
#  ask_for_support          :boolean          default(FALSE), not null
#  aspect                   :string           default("4:5"), not null
#  audience                 :string           default("public"), not null
#  caption                  :text
#  code                     :string
#  comments_count           :integer          default(0), not null
#  comments_mode            :string           default("everyone"), not null
#  likes_count              :integer          default(0), not null
#  members_notified_at      :datetime
#  members_notified_through :bigint
#  photos_count             :integer          default(0), not null
#  pinned_at                :datetime
#  public_preview           :string(160)
#  published_at             :datetime
#  saves_count              :integer          default(0), not null
#  schedule_when_ready_at   :datetime
#  scheduled_at             :datetime
#  show_support_count       :boolean          default(FALSE), not null
#  status                   :string           default("draft"), not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  link_id                  :bigint
#  min_tier_id              :bigint
#  profile_id               :bigint           not null
#  user_id                  :bigint           not null
#
# Indexes
#
#  index_posts_due                        (scheduled_at) WHERE ((status)::text = 'scheduled'::text)
#  index_posts_on_code                    (code) UNIQUE WHERE (code IS NOT NULL)
#  index_posts_on_link_id                 (link_id) UNIQUE
#  index_posts_on_min_tier_id             (min_tier_id)
#  index_posts_on_profile_status_updated  (profile_id,status,updated_at)
#  index_posts_on_user_id                 (user_id)
#  index_posts_published_grid             (profile_id,published_at DESC,id DESC) WHERE ((status)::text = 'published'::text)
#
# Foreign Keys
#
#  fk_rails_...  (link_id => links.id) ON DELETE => nullify
#  fk_rails_...  (min_tier_id => membership_tiers.id) ON DELETE => nullify
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
class Post < ApplicationRecord
  STATUSES = %w[draft scheduled published archived].freeze
  # Who can see a post: everyone, or members (phase 3; `min_tier` narrows it to
  # a tier and those worth as much). Followers and pay-to-unlock come with
  # phases 4–5.
  AUDIENCES = %w[public members].freeze
  # Who may comment (phase 4): anyone signed in, supporters and members, or
  # nobody.
  COMMENTS_MODES = %w[everyone supporters off].freeze
  ASPECTS = %w[4:5 1:1 1.91:1 9:16].freeze
  MAX_PHOTOS = 10
  MAX_PINNED = 3
  CAPTION_LIMIT = 2200
  MAX_TAGS = 30
  # "#art" and "#café", but not "&#39;" or "a#b".
  TAG_PATTERN = /(?<![[:alnum:]_&#])#([[:alpha:]][[:alnum:]_]{0,49})/

  belongs_to :profile
  belongs_to :user
  belongs_to :link, optional: true
  belongs_to :min_tier, class_name: "MembershipTier", optional: true, inverse_of: :posts
  has_many :photos, -> { order(:position, :id) }, class_name: "MediaAsset", dependent: :destroy, inverse_of: :post
  has_many :post_tags, dependent: :delete_all
  has_many :tags, through: :post_tags
  has_many :collection_posts, dependent: :delete_all
  has_many :collections, through: :collection_posts
  has_many :supports, dependent: :nullify
  has_many :daily_stats, class_name: "PostDailyStat", dependent: :delete_all
  # Phase 4. The database deletes these with the post; the notices about
  # them have no foreign key, so they're cleared first.
  has_many :likes, class_name: "PostLike", dependent: :delete_all, inverse_of: :post
  has_many :saves, class_name: "PostSave", dependent: :delete_all, inverse_of: :post
  has_many :comments, dependent: :delete_all, inverse_of: :post
  before_destroy :forget_notices, prepend: true

  validates :status, inclusion: { in: STATUSES }
  validates :audience, inclusion: { in: AUDIENCES }
  validates :comments_mode, inclusion: { in: COMMENTS_MODES }
  validates :aspect, inclusion: { in: ASPECTS }
  validates :caption, length: { maximum: CAPTION_LIMIT }
  validates :public_preview, length: { maximum: 160 }
  validate :tier_is_the_creators, if: :min_tier_id?
  validate :scheduled_in_the_future, if: -> { status == "scheduled" && (will_save_change_to_scheduled_at? || will_save_change_to_status?) }
  validate :content_ready, if: -> { status.in?(%w[scheduled published]) && will_save_change_to_status? }

  # A draft waiting for its photos (PendingSchedule) stops waiting once it's
  # scheduled or out by any other way.
  before_save -> { self.schedule_when_ready_at = nil }, if: -> { schedule_when_ready_at? && !draft? }
  after_save :sync_tags, if: :saved_change_to_caption?

  scope :published, -> { where(status: "published") }
  scope :newest_first, -> { order(published_at: :desc, id: :desc) }
  scope :pinned_first, -> { where.not(pinned_at: nil).order(pinned_at: :desc) }
  scope :due, ->(now = Time.current) { where(status: "scheduled").where(scheduled_at: ..now) }
  # The calendar (Phase 6): what went out (published, or archived since) by
  # when it went out, and what's waiting (scheduled) by when it will, from
  # `from` up to `to`, oldest first.
  scope :on_calendar, lambda { |from, to|
    went_out = where(status: %w[published archived], published_at: from...to)
    waiting = where(status: "scheduled", scheduled_at: from...to)
    went_out.or(waiting).order(Arel.sql("COALESCE(posts.scheduled_at, posts.published_at), posts.id"))
  }

  STATUSES.each { |name| define_method("#{name}?") { status == name } }

  def pinned? = pinned_at.present?
  def members_only? = audience == "members"
  def page_path = "/@#{profile.handle}/p/#{code}"
  def page_url = "#{profile.public_url}/p/#{code}"
  def short_url = link&.shortened_url

  def extracted_tags
    caption.to_s.scan(TAG_PATTERN).flatten.map(&:downcase).uniq.first(MAX_TAGS)
  end

  # ── Moving between states ──────────────────────────────────────────────────

  def publish!(at: Time.current)
    transaction do
      self.status = "published"
      self.published_at ||= at
      self.scheduled_at = nil
      save!
      ensure_link!
    end
    PostAltTextJob.perform_later(id) if photos.any? { |photo| !photo.video? && photo.alt_text.blank? }
    MemberPostEmailJob.perform_later(id) if members_only? && members_notified_at.nil?
    self
  end

  # Photos of members-only posts live under private keys, reachable only
  # through short-lived signed addresses; everyone else's under public ones.
  def place_photos!
    target = members_only? ? "private" : "public"
    photos.each { |photo| photo.move_to!(photo.video? && !published? ? "private" : target) }
  end

  def schedule!(at)
    transaction do
      self.status = "scheduled"
      self.scheduled_at = at
      save!
      ensure_link!
    end
    self
  end

  def unschedule!
    update!(status: "draft", scheduled_at: nil)
  end

  def archive!
    update!(status: "archived", pinned_at: nil)
  end

  def restore!
    update!(status: "published")
  end

  # Up to three, newest pin first. Only what visitors can see can be pinned.
  def pin!
    raise ArgumentError, "Only a published post can be pinned." unless published?

    transaction do
      profile.lock!("FOR NO KEY UPDATE")
      pinned = profile.posts.where.not(id: id).where.not(pinned_at: nil)
      raise ArgumentError, "You can pin up to #{MAX_PINNED} posts. Unpin one first." if pinned.count >= MAX_PINNED

      update!(pinned_at: Time.current)
    end
  end

  def unpin!
    update!(pinned_at: nil)
  end

  # The post's own short link, made once.
  def ensure_link!
    return link if link

    # Reload the handle and serialize with renames until the link is visible.
    # Other new posts can still take their foreign key locks on this profile.
    profile.with_lock("FOR NO KEY UPDATE") do
      made = Link.create!(user: user, original_url: profile.public_url, title: link_title)
      update_columns(link_id: made.id, code: made.lookup_code, updated_at: Time.current)
      made.update_column(:original_url, page_url)
      made
    end
  end

  def link_title
    words = caption.to_s.gsub(TAG_PATTERN, "").squish.presence
    words ? "Post: #{words.truncate(60)}" : "Post by @#{profile.handle}"
  end

  # ── Numbers ────────────────────────────────────────────────────────────────

  def supporters_count = supports.paid.count

  # Text can stand alone, but never bypass review of an attached photo.
  def content_problem(list = photos.to_a)
    return "A video must be the only attachment." if list.size > 1 && list.any?(&:video?)
    return "This video is waiting for review." if list.any? { |item| item.video? && item.held? }
    return "Write a post or add a photo." if list.empty? && caption.blank?
    return "A post can have up to #{MAX_PHOTOS} photos." if list.size > MAX_PHOTOS
    return "A photo is waiting for a review before it can be posted." if list.any?(&:held?)
    return "A photo couldn't be used. Remove it and try another." if list.any? { |photo| photo.status == "failed" }

    "Your photos are still being prepared. Try again in a moment." unless list.all?(&:ready?)
  end

  private

  def forget_notices
    SocialNotices.forget_post!(self)
  end

  def tier_is_the_creators
    errors.add(:min_tier, "must be one of your own tiers") unless min_tier&.profile_id == profile_id
  end

  def scheduled_in_the_future
    errors.add(:scheduled_at, "must be in the future") if scheduled_at.blank? || scheduled_at <= Time.current
  end

  def content_ready
    # A draft or scheduled post can predate the reviewer's upload exclusion.
    if ChildSafety.launch_conflict?(user_id) && photos.any?
      errors.add(:base, "Remove the photos to publish a text post from the review account.")
      return
    end

    if persisted?
      # Serialize with admin takedowns until save commits. Lock a separate
      # projection: reloading self here would discard the pending transition.
      self.class.lock.select(:id).find(id)
      if Report.uncached { Report.exists?(subject: self, status: "actioned") }
        errors.add(:base, "This post was removed by thin.ly and cannot be republished.")
        return
      end
    end

    problem = content_problem
    errors.add(:base, problem) if problem
  end

  def sync_tags
    names = extracted_tags
    if names.empty?
      post_tags.delete_all
      return
    end

    now = Time.current
    Tag.insert_all(names.map { |name| { name: name, created_at: now, updated_at: now } }, unique_by: :name)
    ids = Tag.where(name: names).pluck(:id)
    post_tags.where.not(tag_id: ids).delete_all
    PostTag.insert_all(ids.map { |tag_id| { post_id: id, tag_id: tag_id, created_at: now, updated_at: now } },
                       unique_by: %i[post_id tag_id])
  end
end
