# == Schema Information
#
# Table name: brand_claim_events
#
#  id             :bigint           not null, primary key
#  note           :text
#  status         :string           not null
#  created_at     :datetime         not null
#  actor_id       :bigint
#  brand_claim_id :bigint           not null
#
# Indexes
#
#  index_brand_claim_events_on_actor_id        (actor_id)
#  index_brand_claim_events_on_brand_claim_id  (brand_claim_id)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id) ON DELETE => nullify
#  fk_rails_...  (brand_claim_id => brand_claims.id) ON DELETE => cascade
#
class BrandClaimEvent < ApplicationRecord
  belongs_to :brand_claim
  belongs_to :actor, class_name: "User", optional: true
end
