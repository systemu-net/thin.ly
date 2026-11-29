# A fan's home lists the creators they supported as a guest too, matched on the
# email they have just proved is theirs (Api::V1::FanController#home).
class IndexSupportsOnSupporterEmail < ActiveRecord::Migration[7.2]
  def change
    add_index :supports, "lower(supporter_email)", name: "index_supports_on_lower_supporter_email"
  end
end
