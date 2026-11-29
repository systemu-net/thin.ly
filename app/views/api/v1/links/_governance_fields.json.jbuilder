json.state link.state
json.governance_enabled link.governance_enabled
json.activates_at link.activates_at
json.expires_at link.expires_at
json.click_cap link.click_cap
json.expired_redirect_url link.expired_redirect_url
json.paused_redirect_url link.paused_redirect_url
json.link_campaign_id link.link_campaign_id
# The address to show and share: the customer's own domain while it is live,
# thin.ly otherwise (CUSTOM_DOMAINS.md). thinly_url always works.
json.short_url link.shortened_url
json.thinly_url link.thinly_url
json.custom_domain_id link.custom_domain_id
json.domain(link.custom_domain&.live? ? link.custom_domain.hostname : nil)
