# How fast creator pages are for real visitors (CREATOR_PAGES.md §12): Core Web
# Vitals from visits, kept as daily counts per value range rather than a row
# per visit. That is enough for the p75 the targets are set on, and stores
# nothing about who visited.
class CreateWebVitalBuckets < ActiveRecord::Migration[7.2]
  def change
    create_table :web_vital_buckets do |t|
      t.date :date, null: false
      t.string :metric, null: false
      t.string :page, null: false
      t.string :device, null: false
      t.integer :bucket, null: false
      t.integer :count, null: false, default: 0
      t.timestamps
    end
    add_index :web_vital_buckets, %i[date metric page device bucket], unique: true, name: "index_web_vital_buckets_once"
  end
end
