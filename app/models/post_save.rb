# == Schema Information
#
# Table name: post_saves
#
#  id         :bigint           not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  post_id    :bigint           not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_post_saves_newest_per_user         (user_id,created_at DESC,id DESC)
#  index_post_saves_on_post_id              (post_id)
#  index_post_saves_on_user_id_and_post_id  (user_id,post_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (post_id => posts.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#

# A post someone saved for later: their Saved tab (CREATOR_PAGES.md §3,
# phase 4). Only they see it; the creator sees how many saves a post has.
class PostSave < ApplicationRecord
  belongs_to :post, inverse_of: :saves
  belongs_to :user

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
end
