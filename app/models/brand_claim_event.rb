class BrandClaimEvent < ApplicationRecord
  belongs_to :brand_claim
  belongs_to :actor, class_name: "User", optional: true
end
