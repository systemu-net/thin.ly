# Pixel manager. A customer saves their ad-platform pixel ids once and attaches
# them to campaigns or single links; everyone who clicks is added to that
# platform's retargeting audience on the way through — including clicks to
# pages the customer does not own and could never tag themselves.
class CreateTrackingPixels < ActiveRecord::Migration[7.2]
  def change
    create_table :tracking_pixels do |t|
      t.references :user, null: false, foreign_key: true
      t.string  :provider, null: false
      t.string  :pixel_id, null: false
      t.string  :name
      t.boolean :active, null: false, default: true
      # skip_regulated: never fire for visitors in consent-regulated regions
      # ask:            ask those visitors first, fire only on "allow"
      # always:         the customer attests they already hold a lawful basis
      t.string  :consent_mode, null: false, default: "skip_regulated"
      t.timestamps
    end

    add_index :tracking_pixels, %i[user_id provider pixel_id], unique: true

    create_table :pixel_attachments do |t|
      t.references :tracking_pixel, null: false, foreign_key: { on_delete: :cascade }
      t.references :attachable, polymorphic: true, null: false
      t.timestamps
    end

    add_index :pixel_attachments, %i[tracking_pixel_id attachable_type attachable_id],
              unique: true, name: "index_pixel_attachments_uniqueness"
  end
end
