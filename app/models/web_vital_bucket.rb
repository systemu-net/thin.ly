# == Schema Information
#
# Table name: web_vital_buckets
#
#  id         :bigint           not null, primary key
#  bucket     :integer          not null
#  count      :integer          default(0), not null
#  date       :date             not null
#  device     :string           not null
#  metric     :string           not null
#  page       :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
# Indexes
#
#  index_web_vital_buckets_once  (date,metric,page,device,bucket) UNIQUE
#
class WebVitalBucket < ApplicationRecord
  validates :metric, inclusion: { in: WebVitals::METRICS.keys }
  validates :page, inclusion: { in: WebVitals::PAGES }
  validates :device, inclusion: { in: WebVitals::DEVICES }
end
