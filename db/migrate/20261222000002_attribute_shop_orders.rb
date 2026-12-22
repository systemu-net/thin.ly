class AttributeShopOrders < ActiveRecord::Migration[7.2]
  def change
    # As with supports, historical orders outlive the raw click data.
    add_column :shop_orders, :click_id, :bigint
    add_index :shop_orders, :file_key, where: "file_key IS NOT NULL"
  end
end
