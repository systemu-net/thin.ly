# == Schema Information
#
# Table name: profiles
#
#  id                      :bigint           not null, primary key
#  accent                  :string           default("violet"), not null
#  bio                     :text
#  display_name            :string
#  features                :jsonb            not null
#  followers_count         :integer          default(0), not null
#  following_count         :integer          default(0), not null
#  handle                  :string           not null
#  hidden_words            :jsonb            not null
#  hide_offensive_comments :boolean          default(TRUE), not null
#  location                :string
#  privacy                 :jsonb            not null
#  published_at            :datetime
#  social_order            :jsonb            not null
#  socials                 :jsonb            not null
#  verified                :boolean          default(FALSE), not null
#  website                 :string
#  created_at              :datetime         not null
#  updated_at              :datetime         not null
#  cover_media_asset_id    :bigint
#  user_id                 :bigint           not null
#
# Indexes
#
#  index_profiles_on_cover_media_asset_id  (cover_media_asset_id)
#  index_profiles_on_display_name_trgm     (lower((COALESCE(display_name, ''::character varying))::text) gin_trgm_ops) USING gin
#  index_profiles_on_handle_trgm           (lower((handle)::text) gin_trgm_ops) USING gin
#  index_profiles_on_lower_handle          (lower((handle)::text)) UNIQUE
#  index_profiles_on_user_id               (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (cover_media_asset_id => media_assets.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id)
#
FactoryBot.define do
  factory :profile do
    sequence(:handle) { |n| "handle#{n}" }
    display_name { "Test User" }

    # User#create_default_profile (after_commit) already builds a profile, and
    # profiles.user_id is unique — so reuse that record instead of creating a
    # second one for the same user.
    initialize_with { create(:user).profile }
  end
end
