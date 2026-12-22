class GuestShopCheckout < ActiveRecord::Migration[7.2]
  def change
    # A missing buyer alone can also mean a deleted account. Only explicitly
    # guest orders can be confirmed publicly or redeemed by email.
    add_column :shop_orders, :guest_key, :uuid
    add_column :shop_orders, :guest_email, :string
    add_index :shop_orders, [ :shop_listing_id, :guest_key ], unique: true,
              where: "guest_key IS NOT NULL AND status IN ('pending','delivered')",
              name: "one_active_guest_checkout"
    add_check_constraint :shop_orders,
                         "(guest_key IS NULL AND guest_email IS NULL) OR (guest_key IS NOT NULL AND buyer_id IS NULL AND kind = 'download')",
                         name: "guest_downloads_only"
  end
end
