# Shared setup for creator-page post specs (CREATOR_PAGES.md, phase 2). Photos
# are made ready without ImageMagick: rows with the sizes the pipeline would
# have written, so request specs stay fast and run anywhere.
module PostHelpers
  # A creator with a public page called `handle` and posts switched on.
  def make_poster(user = create(:user), handle: "maria")
    user.profile.update!(handle: handle)
    user.profile.enable_feature!(:posts)
    user.profile
  end

  def ready_photo(user, **attributes)
    token = SecureRandom.base36(MediaAsset::TOKEN_LENGTH)
    variants = %w[w320 w640 w1080 grid master].to_h do |name|
      width = name == "grid" ? 640 : name.delete_prefix("w").to_i.nonzero? || 2000
      height = name == "grid" ? 800 : (width * 1.25).round
      [ name, { "key" => "media/public/#{token}/#{name}.webp", "width" => width, "height" => height, "bytes" => 1000 } ]
    end
    MediaAsset.create!({
      user: user, token: token, content_type: "image/jpeg", byte_size: 50_000, status: "ready",
      width: 2000, height: 2500, variants: variants, placeholder: "data:image/webp;base64,AAAA",
      dominant_color: "#a0b0c0", processed_at: Time.current
    }.merge(attributes))
  end

  # A published post with `photos` ready photos.
  def publish_post(profile, caption: "A photo", photos: 1, at: Time.current, **attributes)
    post = profile.posts.create!({ user: profile.user, caption: caption }.merge(attributes))
    photos.times { |index| ready_photo(profile.user, post: post, position: index) }
    post.update_columns(photos_count: photos)
    post.photos.reset
    post.publish!(at: at)
    post
  end

  # A post with one ready photo waiting to go out at `at`, which may be in the
  # past: one the publisher hasn't got to yet.
  def waiting_post(profile, at:)
    post = profile.posts.create!(user: profile.user, caption: "Soon")
    ready_photo(profile.user, post: post, position: 0)
    post.update_columns(photos_count: 1)
    post.photos.reset
    post.schedule!(1.day.from_now)
    post.update_columns(scheduled_at: at)
    post
  end
end

RSpec.configure do |config|
  config.include PostHelpers
end
