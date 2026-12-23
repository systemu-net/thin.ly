# == Schema Information
#
# Table name: brand_pages
#
#  id                   :bigint           not null, primary key
#  content              :jsonb            not null
#  description          :text
#  lookup_code          :string           not null
#  published_at         :datetime
#  published_url        :string
#  status               :string           default("DRAFT"), not null
#  title                :string           default("Untitled"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  published_version_id :bigint
#  user_id              :bigint           not null
#
# Indexes
#
#  index_brand_pages_on_lookup_code           (lookup_code) UNIQUE
#  index_brand_pages_on_published_at          (published_at)
#  index_brand_pages_on_published_version_id  (published_version_id)
#  index_brand_pages_on_status                (status)
#  index_brand_pages_on_user_id               (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (published_version_id => brand_pages.id)
#  fk_rails_...  (user_id => users.id)
#
# Historical rows only. Keep dependent cleanup for account deletion and the
# self-reference between a draft and its published copy.
class BrandPage < ApplicationRecord
  belongs_to :user
  belongs_to :published_version, class_name: "BrandPage", optional: true
  has_one :draft_version, class_name: "BrandPage", foreign_key: :published_version_id, dependent: :nullify
  has_many :page_views, dependent: :delete_all
  has_many :api_requests, as: :logable, dependent: :destroy
  has_many :resources, foreign_key: :page_id, dependent: :delete_all
end
