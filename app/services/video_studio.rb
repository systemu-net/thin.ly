# A template is a set of editable scene titles and a closing card. QR rows
# are data, not HTML: the browser can draw them on an exportable canvas
# without loading cross-origin images or sending the handle to a vendor.
module VideoStudio
  def self.for(profile)
    address = "thin.ly/@#{profile.handle}"
    public_page = profile.published? && profile.is_public?
    {
      can_post: MediaStorage.video_uploads_enabled?(profile.user),
      max_seconds: MediaAsset::MAX_VIDEO_SECONDS,
      automatic: {
        title: profile.display_name.to_s.squish.truncate(40).presence || "@#{profile.handle}",
        closing: profile.allow_follow? ? "Follow for more" : "Visit my page",
        outro: public_page
      },
      templates: [
        {
          id: "build", name: "Build in Public",
          titles: [ "What I'm building", "Behind the scenes", "The latest update" ],
          closing: "Follow the build", destination: address, qr: qr(address)
        },
        {
          id: "promo", name: "Promote thin.ly",
          titles: [ "One link for all your work", "Share posts and videos", "Offer memberships" ],
          tagline: "You create. thin.ly takes care of the rest.",
          closing: "Create your page", destination: "thin.ly", qr: qr("thin.ly"), example: address
        }
      ]
    }
  end

  def self.qr(address)
    RQRCode::QRCode.new("https://#{address}", level: :m).modules.map do |row|
      row.map { |dark| dark ? "1" : "0" }.join
    end
  end
end
