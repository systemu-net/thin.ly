# == Schema Information
#
# Table name: post_likes
#
#  id         :bigint           not null, primary key
#  reaction   :string           default("heart"), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  post_id    :bigint           not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_post_likes_on_post_id_and_user_id  (post_id,user_id) UNIQUE
#  index_post_likes_on_user_id              (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (post_id => posts.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#

# A like on a post (CREATOR_PAGES.md §1, phase 4). Made and removed through
# Engagement, which keeps `posts.likes_count` in step.
class PostLike < ApplicationRecord
  REACTIONS = %w[heart thumbs_up smile laugh wow fire].freeze

  validates :reaction, inclusion: { in: REACTIONS }
  belongs_to :post, inverse_of: :likes
  belongs_to :user
end
