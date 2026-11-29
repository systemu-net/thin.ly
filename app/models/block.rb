# == Schema Information
#
# Table name: blocks
#
#  id         :bigint           not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  blocked_id :bigint           not null
#  blocker_id :bigint           not null
#
# Indexes
#
#  index_blocks_on_blocked_id                 (blocked_id)
#  index_blocks_on_blocker_id_and_blocked_id  (blocker_id,blocked_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (blocked_id => users.id) ON DELETE => cascade
#  fk_rails_...  (blocker_id => users.id) ON DELETE => cascade
#
class Block < ApplicationRecord
  belongs_to :blocker, class_name: "User", inverse_of: :blocks_made
  belongs_to :blocked, class_name: "User", inverse_of: :blocks_received

  validates :blocked_id, uniqueness: { scope: :blocker_id }
  validate :not_self

  # Phase 4: follows, likes, comments and notices between them go too.
  after_create_commit { SocialCleanup.between!(blocker, blocked) }

  def self.between?(one, other)
    return false if one.nil? || other.nil? || one.id == other.id

    where(blocker_id: one.id, blocked_id: other.id).or(where(blocker_id: other.id, blocked_id: one.id)).exists?
  end

  private

  def not_self
    errors.add(:blocked, "can't be yourself") if blocker_id.present? && blocker_id == blocked_id
  end
end
