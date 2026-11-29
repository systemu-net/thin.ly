# The customer's own thin.ly page (thin.ly/@handle) as a campaign destination.
#
# A Supporters campaign sends people there by default. thin.ly already knows
# that page, so:
#   * the planner reads it from the profile instead of fetching it —
#     SiteInspector would see thin.ly's branding rather than the creator's,
#     and it refuses local addresses in development;
#   * the report knows its supports and memberships are counted with no
#     snippet to install.
module OwnPage
  module_function

  # Is `url` the user's own page (or a page under it, such as one of their
  # posts)? Read the way people type it: any thin.ly host, with or without
  # www, any case, any query string.
  def own?(user, url)
    handle = user&.profile&.handle.presence or return false
    return false unless SupportPayments.profile_url?(url)

    handle_in(url) == handle.downcase
  end

  # What SiteInspector would report about the page, taken from the profile.
  # nil when `url` is not the user's own page.
  def site(user, url)
    return nil unless own?(user, url)

    profile = user.profile
    name = profile.display_name.to_s.squish.presence || "@#{profile.handle}"
    {
      "ok" => true,
      "own_page" => true,
      # Whether a visitor can pay there now; the wizard warns when not.
      "taking_support" => SupportPayments.live_page(profile).present?,
      "url" => profile.public_url,
      "title" => name.truncate(140),
      "description" => profile.bio.to_s.squish.presence&.truncate(300),
      "brand" => name.truncate(40),
      "audience" => "creators",
      "goal" => CampaignCatalog.available?("supporters") ? "supporters" : nil,
      "headings" => []
    }
  end

  def handle_in(url)
    URI.parse(url.to_s.strip).path.to_s[%r{\A/@([^/]+)}, 1].to_s.downcase.presence
  rescue URI::InvalidURIError
    nil
  end
end
