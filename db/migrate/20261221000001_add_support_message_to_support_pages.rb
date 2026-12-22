class AddSupportMessageToSupportPages < ActiveRecord::Migration[7.2]
  def change
    add_column :support_pages, :support_message, :text
  end
end
