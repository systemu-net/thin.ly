class TrackShopChannels < ActiveRecord::Migration[7.2]
  def up
    add_reference :links, :shop_listing, foreign_key: true, index: false
    add_column :links, :shop_channel, :string
    add_index :links, "shop_listing_id, lower(shop_channel)", unique: true,
              where: "shop_listing_id IS NOT NULL", name: "unique_shop_channel"

    # Orders keep the attribution even after raw clicks are retired.
    add_column :shop_orders, :click_uid, :string
    add_column :shop_orders, :source_link_id, :bigint
    add_column :shop_orders, :source_label, :string
    add_column :shop_orders, :source_qr, :boolean, default: false, null: false
    execute <<~SQL
      UPDATE shop_orders AS o
      SET source_link_id = l.id,
          source_label = COALESCE(campaign_channels.name, NULLIF(l.title, ''), l.lookup_code),
          source_qr = COALESCE(c.source = 'qr', false)
      FROM clicks c
      JOIN links l ON l.id = c.link_id
      LEFT JOIN campaign_channels ON campaign_channels.id = l.campaign_channel_id
      JOIN profiles p ON p.user_id = l.user_id
      JOIN shop_listings s ON s.profile_id = p.id
      WHERE o.shop_listing_id = s.id AND o.click_id = c.id AND c.is_bot = false
    SQL

    Link.reset_column_information
    ShopListing.includes(profile: :user).find_each(&:ensure_product_link!)
  end

  def down
    # Leave addresses already in print resolving as ordinary links.
    remove_index :links, name: "unique_shop_channel"
    remove_reference :links, :shop_listing, foreign_key: true, index: false
    remove_column :links, :shop_channel
    remove_columns :shop_orders, :click_uid, :source_link_id, :source_label, :source_qr
  end
end
