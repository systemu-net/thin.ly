# == Schema Information
#
# Table name: collection_posts
#
#  id            :bigint           not null, primary key
#  position      :integer          default(0), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  collection_id :bigint           not null
#  post_id       :bigint           not null
#
# Indexes
#
#  index_collection_posts_on_collection_id_and_position  (collection_id,position)
#  index_collection_posts_on_collection_id_and_post_id   (collection_id,post_id) UNIQUE
#  index_collection_posts_on_post_id                     (post_id)
#
# Foreign Keys
#
#  fk_rails_...  (collection_id => collections.id) ON DELETE => cascade
#  fk_rails_...  (post_id => posts.id) ON DELETE => cascade
#
class CollectionPost < ApplicationRecord
  belongs_to :collection
  belongs_to :post
end
