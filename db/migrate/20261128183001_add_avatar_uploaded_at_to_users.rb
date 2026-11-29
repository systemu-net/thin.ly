# When the account last put a photo of its own on its page. Every account
# starts with a generated pattern for a photo (User#generate_default_avatar),
# stored under the same name as an upload, so this is what tells the two apart:
# Home's setup steps ask for a photo of your own (PageSetup).
class AddAvatarUploadedAtToUsers < ActiveRecord::Migration[7.2]
  def change
    add_column :users, :avatar_uploaded_at, :datetime
  end
end
