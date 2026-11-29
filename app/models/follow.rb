# == Schema Information
#
# Table name: follows
#
#  id          :bigint           not null, primary key
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  follower_id :bigint           not null
#  profile_id  :bigint           not null
#
# Indexes
#
#  index_follows_newest_per_profile             (profile_id,created_at DESC,id DESC)
#  index_follows_on_follower_id_and_profile_id  (follower_id,profile_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (follower_id => users.id) ON DELETE => cascade
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#

# Someone following a creator's page (CREATOR_PAGES.md §3, phase 4). Made and
# removed through Engagement, which keeps the two counters in step.
class Follow < ApplicationRecord
  belongs_to :follower, class_name: "User", inverse_of: :follows
  belongs_to :profile, inverse_of: :follows

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
end
