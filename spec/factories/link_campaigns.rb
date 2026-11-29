# == Schema Information
#
# Table name: link_campaigns
#
#  id                :bigint           not null, primary key
#  accent_color      :string           default("#7c3aed"), not null
#  audience          :string
#  audience_notes    :text
#  brand_name        :string
#  budget_cents      :bigint           default(0), not null
#  currency          :string           default("USD"), not null
#  default           :boolean          default(FALSE), not null
#  description       :text
#  destination_url   :string
#  ends_on           :date
#  goal              :string
#  kpi_target        :integer
#  launched_at       :datetime
#  name              :string           not null
#  offer             :text
#  plan              :jsonb            not null
#  starts_on         :date
#  state             :string           default("active"), not null
#  track_conversions :boolean          default(TRUE), not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  user_id           :bigint           not null
#
# Indexes
#
#  index_link_campaigns_on_accent_color      (accent_color)
#  index_link_campaigns_on_user_id           (user_id)
#  index_link_campaigns_on_user_id_and_goal  (user_id,goal)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
FactoryBot.define do
  factory :link_campaign do
    name { "Test Campaign" }
    state { "active" }
    description { "A test campaign" }
    association :user

    # A guided campaign: a goal and a budget, as CampaignLauncher makes them.
    # Only these count toward the plan's campaigns.
    trait :guided do
      goal { "awareness" }
      budget_cents { 10_000 }
      launched_at { Time.current }
    end
  end
end
