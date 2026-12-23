class AddPublicPreviewToPosts < ActiveRecord::Migration[8.1]
  def change
    add_column :posts, :public_preview, :string, limit: 160
  end
end
