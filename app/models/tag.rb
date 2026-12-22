# == Schema Information
#
# Table name: tags
#
#  id         :bigint           not null, primary key
#  name       :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
# Indexes
#
#  index_tags_on_name       (name) UNIQUE
#  index_tags_on_name_trgm  (name gin_trgm_ops) USING gin
#

# A #tag taken from captions (Post#extracted_tags): lowercase and unique. Its
# page lists every findable post that carries it, and search finds it as you
# type (Discovery).
class Tag < ApplicationRecord
  has_many :post_tags, dependent: :delete_all
  has_many :posts, through: :post_tags

  validates :name, presence: true, uniqueness: true, format: { with: /\A[[:alpha:]][[:alnum:]_]{0,49}\z/ }
end
