# == Schema Information
#
# Table name: collections
#
#  id                   :bigint           not null, primary key
#  position             :integer          default(0), not null
#  title                :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  cover_media_asset_id :bigint
#  profile_id           :bigint           not null
#
# Indexes
#
#  index_collections_on_cover_media_asset_id     (cover_media_asset_id)
#  index_collections_on_profile_id_and_position  (profile_id,position)
#
# Foreign Keys
#
#  fk_rails_...  (cover_media_asset_id => media_assets.id) ON DELETE => nullify
#  fk_rails_...  (profile_id => profiles.id) ON DELETE => cascade
#
class Collection < ApplicationRecord
  TITLE_LIMIT = 30
  MAX_PER_PROFILE = 12
  MAX_POSTS = 100

  belongs_to :profile
  belongs_to :cover_media_asset, class_name: "MediaAsset", optional: true
  has_many :collection_posts, -> { order(:position, :id) }, dependent: :delete_all, inverse_of: :collection
  has_many :posts, through: :collection_posts

  validates :title, presence: true, length: { maximum: TITLE_LIMIT }
  validate :within_limit, on: :create
  validate :cover_is_the_creators, if: :will_save_change_to_cover_media_asset_id?

  scope :ordered, -> { order(:position, :id) }

  # What visitors see: the published posts, in the creator's order.
  def visible_posts
    posts.merge(Post.published).reorder("collection_posts.position ASC, collection_posts.id ASC")
  end

  # Text posts can lead a highlight without displacing its first available photo.
  def cover
    return cover_media_asset if cover_media_asset&.ready?

    visible_posts.where("posts.photos_count > 0").includes(:photos).first&.photos&.first
  end

  # Replaces the posts, in this order. Ids that aren't this creator's are
  # ignored, never added.
  def assign_posts!(post_ids)
    ids = Array(post_ids).map(&:to_i).uniq.first(MAX_POSTS)
    allowed = profile.posts.where(id: ids).pluck(:id).to_set
    ordered = ids.select { |id| allowed.include?(id) }
    now = Time.current
    transaction do
      collection_posts.delete_all
      next if ordered.empty?

      CollectionPost.insert_all(ordered.each_with_index.map do |post_id, index|
        { collection_id: id, post_id: post_id, position: index, created_at: now, updated_at: now }
      end)
    end
    collection_posts.reset
    self
  end

  private

  def within_limit
    return unless profile && profile.collections.count >= MAX_PER_PROFILE

    errors.add(:base, "You can have up to #{MAX_PER_PROFILE} highlights.")
  end

  def cover_is_the_creators
    return if cover_media_asset.nil? || cover_media_asset.post&.profile_id == profile_id

    errors.add(:cover_media_asset, "must be one of your own photos")
  end
end
