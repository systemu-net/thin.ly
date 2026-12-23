# == Schema Information
#
# Table name: page_views
#
#  id              :bigint           not null, primary key
#  browser         :string
#  browser_version :string
#  city            :string
#  country         :string
#  device_type     :string
#  ip_address      :string
#  os              :string
#  os_version      :string
#  referrer        :string
#  region          :string
#  user_agent      :text
#  visited_at      :datetime         not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  brand_page_id   :bigint           not null
#
# Indexes
#
#  index_page_views_on_brand_page_id                 (brand_page_id)
#  index_page_views_on_brand_page_id_and_visited_at  (brand_page_id,visited_at)
#  index_page_views_on_country                       (country)
#  index_page_views_on_device_type                   (device_type)
#  index_page_views_on_visited_at                    (visited_at)
#
# Foreign Keys
#
#  fk_rails_...  (brand_page_id => brand_pages.id)
#
class PageView < ApplicationRecord
  belongs_to :brand_page
end
