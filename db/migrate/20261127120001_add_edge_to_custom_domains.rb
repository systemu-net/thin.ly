# The HTTPS edge's record of each customer domain (CloudFront SaaS Manager: one
# distribution tenant per domain) — CUSTOM_DOMAINS.md, "HTTPS at the edge".
#
# edge_id            the tenant's id, once thin.ly asked for one
# edge_requested_at  when a certificate was last asked for
# edge_requests      how many times, so a domain that keeps failing stops asking
class AddEdgeToCustomDomains < ActiveRecord::Migration[7.2]
  def change
    add_column :custom_domains, :edge_id, :string
    add_column :custom_domains, :edge_requested_at, :datetime
    add_column :custom_domains, :edge_requests, :integer, default: 0, null: false
    add_index :custom_domains, :edge_id, unique: true, where: "edge_id IS NOT NULL"
  end
end
