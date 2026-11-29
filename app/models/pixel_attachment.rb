# == Schema Information
#
# Table name: pixel_attachments
#
#  id                :bigint           not null, primary key
#  attachable_type   :string           not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  attachable_id     :bigint           not null
#  tracking_pixel_id :bigint           not null
#
# Indexes
#
#  index_pixel_attachments_on_attachable         (attachable_type,attachable_id)
#  index_pixel_attachments_on_tracking_pixel_id  (tracking_pixel_id)
#  index_pixel_attachments_uniqueness            (tracking_pixel_id,attachable_type,attachable_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (tracking_pixel_id => tracking_pixels.id) ON DELETE => cascade
#

# Joins a saved pixel to the thing whose clicks should fire it: a whole
# campaign, or one link.
class PixelAttachment < ApplicationRecord
  ATTACHABLES = %w[LinkCampaign Link].freeze

  belongs_to :tracking_pixel
  belongs_to :attachable, polymorphic: true

  validates :attachable_type, inclusion: { in: ATTACHABLES }
  validates :tracking_pixel_id, uniqueness: { scope: %i[attachable_type attachable_id] }
end
