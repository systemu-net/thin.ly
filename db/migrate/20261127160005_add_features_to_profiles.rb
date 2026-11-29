# Every creator-pages phase ships behind a per-creator switch (CREATOR_PAGES.md
# §7): @sdemian and about ten friendly creators first, then everyone.
class AddFeaturesToProfiles < ActiveRecord::Migration[7.2]
  def change
    add_column :profiles, :features, :jsonb, null: false, default: []
  end
end
