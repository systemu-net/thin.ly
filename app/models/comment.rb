# == Schema Information
#
# Table name: comments
#
#  id             :bigint           not null, primary key
#  body           :text             not null
#  held_for       :jsonb            not null
#  held_offensive :boolean          default(FALSE), not null
#  removed_at     :datetime
#  replies_count  :integer          default(0), not null
#  status         :string           default("visible"), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  parent_id      :bigint
#  post_id        :bigint           not null
#  removed_by_id  :bigint
#  user_id        :bigint           not null
#
# Indexes
#
#  index_comments_held              (post_id,created_at) WHERE ((status)::text = 'held'::text)
#  index_comments_on_parent_thread  (parent_id,created_at,id)
#  index_comments_on_post_thread    (post_id,parent_id,created_at,id)
#  index_comments_on_user_id        (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (parent_id => comments.id) ON DELETE => cascade
#  fk_rails_...  (post_id => posts.id) ON DELETE => cascade
#  fk_rails_...  (removed_by_id => users.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#

# A comment on a post, or a reply to one (CREATOR_PAGES.md §1, phase 4).
#
# One level of replies, as on Instagram: a reply to a reply is filed under
# the same top comment (PostComments.create!). Comments show straight away,
# unless they contain one of the creator's hidden words, or a common
# offensive word while they keep that on (HiddenWords): then they're held for
# the creator to show or remove. The writer deletes their own outright (its
# replies go with it); the post's creator, or an admin acting on a report,
# removes it instead, which hides it from everyone but keeps it for the
# reports queue.
class Comment < ApplicationRecord
  BODY_LIMIT = 1000
  # "held": it has one of the creator's hidden words (`held_for`) or a common
  # offensive word (`held_offensive`), and waits for their review. Only its
  # writer still sees it (they aren't tipped off).
  STATUSES = %w[visible held removed].freeze
  STANDING = %w[visible held].freeze

  belongs_to :post, inverse_of: :comments
  belongs_to :user
  belongs_to :parent, class_name: "Comment", optional: true, inverse_of: :replies
  belongs_to :removed_by, class_name: "User", optional: true
  # The database deletes replies with their comment (on delete cascade).
  has_many :replies, class_name: "Comment", foreign_key: :parent_id, inverse_of: :parent

  validates :body, presence: true, length: { maximum: BODY_LIMIT }
  validates :status, inclusion: { in: STATUSES }
  validate :one_level_of_replies, if: :parent

  scope :visible, -> { where(status: "visible") }
  scope :held, -> { where(status: "held") }
  # Not taken down: shown, or waiting for review.
  scope :standing, -> { where(status: STANDING) }
  scope :top_level, -> { where(parent_id: nil) }
  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
  scope :oldest_first, -> { order(created_at: :asc, id: :asc) }

  def visible? = status == "visible"
  def held? = status == "held"
  def reply? = parent_id.present?
  def thread_id = parent_id || id
  def excerpt(length = 80) = body.to_s.squish.truncate(length)

  private

  def one_level_of_replies
    errors.add(:parent, "must be a top-level comment") if parent.parent_id.present?
    errors.add(:parent, "must be on the same post") if parent.post_id != post_id
  end
end
