# Search (CREATOR_PAGES.md, Phase 6): creators by name or @handle,
# and #tags, as you type. Trigram indexes answer "starts with", "contains"
# and near misses without reading every row.
class AddSearchIndexes < ActiveRecord::Migration[7.2]
  def change
    enable_extension "pg_trgm"
    add_index :profiles, "lower((handle)::text) gin_trgm_ops", using: :gin, name: "index_profiles_on_handle_trgm"
    add_index :profiles, "lower((COALESCE(display_name, ''::character varying))::text) gin_trgm_ops",
              using: :gin, name: "index_profiles_on_display_name_trgm"
    add_index :tags, "name gin_trgm_ops", using: :gin, name: "index_tags_on_name_trgm"
  end
end
