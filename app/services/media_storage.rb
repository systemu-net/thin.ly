# Where creator-page photos live (CREATOR_PAGES.md §9).
#
# Production: a private S3 bucket (MEDIA_BUCKET), served through a CloudFront
# distribution (MEDIA_CDN_HOST). Public sizes are plain CDN addresses; private
# ones (members-only, paid) are CloudFront signed URLs
# (MEDIA_CDN_KEY_PAIR_ID + MEDIA_CDN_PRIVATE_KEY). Without a CDN it falls back
# to presigned S3 addresses.
#
# Development and test (UploadStorage.local?): a folder under tmp/, even when
# MEDIA_BUCKET is set, with a stand-in for S3's presigned upload. Local work
# can never overwrite a production file.
module MediaStorage
  module_function

  def backend
    @backend ||= build
  end

  # Specs swap the backend; nil rebuilds it from ENV.
  def backend=(value)
    @backend = value
  end

  def local? = backend.is_a?(Local)

  # Storage availability for existing files and the shop.
  def configured?
    !Rails.env.production? || ENV["MEDIA_BUCKET"].present?
  end

  def photo_uploads_enabled?(user = nil)
    return false unless photo_intake_open?

    !ChildSafety.pilot_mode || pilot_creator?(user)
  end

  # Production clips require a review queue with original preservation and escalation.
  def video_uploads_enabled?(user = nil)
    return false if Rails.env.production? && !(ENV["MEDIA_VIDEO_UPLOADS_ENABLED"] == "true" && ChildSafety.pilot_mode.present?)

    photo_uploads_enabled?(user)
  end

  # Operator status only. Admission must also check the individual creator.
  def photo_intake_open?
    return false unless configured?
    return true unless Rails.env.production?
    return false unless ENV["MEDIA_UPLOADS_ENABLED"] == "true"

    ChildSafety.blockers.empty?
  end

  # Re-read the grant at each boundary, including jobs queued before revocation.
  def pilot_creator?(user) = pilot_profile(user).present?

  def pilot_profile(user, lock: false)
    return unless user&.persisted?
    return if ChildSafety.founder_pilot? && user.id != ChildSafety.founder_id
    if ChildSafety.creator_launch?
      reviewer_id = ChildSafety.launch_reviewer_id
      return if reviewer_id.nil? || user.id == reviewer_id
    end

    creators = Profile.joins(:user).merge(User.creators)
    creators = creators.where(users: { role: "admin" }) if ChildSafety.founder_pilot?
    creators = creators.lock("FOR SHARE") if lock
    profile = Profile.uncached { creators.find_by(user_id: user.id) }
    profile if profile&.posts_enabled? && (ChildSafety.grant_free? || profile.feature?(:photo_uploads))
  end

  def auto_eligible?(user, lock: false)
    profile = pilot_profile(user, lock: lock)
    profile.present? && (ChildSafety.grant_free? || profile.feature?(:photo_auto_approval))
  end

  def build
    if ENV["MEDIA_BUCKET"].present? && !UploadStorage.local?
      S3.new(
        bucket: ENV["MEDIA_BUCKET"],
        region: ENV["MEDIA_REGION"].presence || S3Uploads.region.presence || "us-east-1",
        cdn_host: ENV["MEDIA_CDN_HOST"].presence,
        key_pair_id: ENV["MEDIA_CDN_KEY_PAIR_ID"].presence,
        private_key: ENV["MEDIA_CDN_PRIVATE_KEY"].presence&.gsub("\\n", "\n")
      )
    elsif Rails.env.production?
      Unconfigured.new
    else
      Local.new(Rails.root.join("tmp", Rails.env.test? ? "media-test" : "media"))
    end
  end

  KEY_FORMAT = %r{\Amedia/(uploads|public|private)/[a-z0-9]+(/([a-z0-9]+\.webp|playback\.mp4))?\z}

  def valid_key?(key) = KEY_FORMAT.match?(key.to_s)

  class S3
    PRESIGN_SECONDS = 15.minutes.to_i
    LONGEST_PRESIGN = 7.days.to_i

    attr_reader :bucket

    def initialize(bucket:, region:, cdn_host: nil, key_pair_id: nil, private_key: nil)
      @bucket = bucket
      @region = region
      @cdn_host = cdn_host
      @key_pair_id = key_pair_id
      @private_key = private_key
    end

    def client
      @client ||= begin
        options = { region: @region }
        if S3Uploads.access_key_id.present? && S3Uploads.secret_access_key.present?
          options[:credentials] = Aws::Credentials.new(S3Uploads.access_key_id, S3Uploads.secret_access_key)
        end
        Aws::S3::Client.new(**options)
      end
    end

    def upload_target(key, content_type:, byte_size:)
      # A browser supplies Content-Length itself. Bind it and the write-once
      # condition into the signature, including for a replay of this URL.
      url = presigner.presigned_url(:put_object, bucket: bucket, key: key, content_type: content_type,
        content_length: byte_size, if_none_match: "*", whitelist_headers: %w[content-length if-none-match],
        expires_in: PRESIGN_SECONDS)
      { url: url, method: "PUT", headers: { "Content-Type" => content_type, "If-None-Match" => "*" } }
    end

    def head(key)
      response = client.head_object(bucket: bucket, key: key)
      { byte_size: response.content_length.to_i }
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
      nil
    end

    def download(key, to:)
      client.get_object(bucket: bucket, key: key, response_target: to.to_s)
    end

    def upload(key, path, content_type:, cache_control:)
      File.open(path, "rb") do |io|
        client.put_object(bucket: bucket, key: key, body: io, content_type: content_type, cache_control: cache_control)
      end
    end

    def delete(*keys)
      keys.compact.uniq.each_slice(1000) do |slice|
        result = client.delete_objects(bucket: bucket, delete: { objects: slice.map { |key| { key: key } }, quiet: true })
        raise IOError, "Media deletion incomplete" if result.errors.any?
      end
    end

    # Server-side copy, with the new key's own caching (a members-only
    # photo moving from public to private must not stay cacheable).
    def copy(from, to, cache_control:)
      client.copy_object(bucket: bucket, copy_source: "#{bucket}/#{from}", key: to, metadata_directive: "REPLACE",
                         content_type: to.end_with?(".mp4") ? MediaAsset::VIDEO_TYPE : "image/webp", cache_control: cache_control)
    end

    # Public sizes are cached at the edge for a year. When a photo stops being
    # public, its old addresses are dropped from the CDN too (MEDIA_CDN_DISTRIBUTION_ID).
    def invalidate(keys)
      distribution = ENV["MEDIA_CDN_DISTRIBUTION_ID"].presence
      return if keys.blank?
      return Rails.logger.warn("[MediaStorage] no MEDIA_CDN_DISTRIBUTION_ID: #{keys.size} public copies stay cached until they expire") unless distribution

      Aws::CloudFront::Client.new(region: "us-east-1").create_invalidation(
        distribution_id: distribution,
        invalidation_batch: { caller_reference: SecureRandom.hex(12), paths: { quantity: keys.size, items: keys.map { |key| "/#{key}" } } }
      )
    end

    def public_url(key)
      @cdn_host ? "https://#{@cdn_host}/#{key}" : presigner.presigned_url(:get_object, bucket: bucket, key: key, expires_in: LONGEST_PRESIGN)
    end

    def private_url(key, expires_in:)
      if @cdn_host && @key_pair_id && @private_key
        signer = Aws::CloudFront::UrlSigner.new(key_pair_id: @key_pair_id, private_key: @private_key)
        signer.signed_url("https://#{@cdn_host}/#{key}", expires: Time.current + expires_in)
      else
        presigner.presigned_url(:get_object, bucket: bucket, key: key, expires_in: [ expires_in.to_i, LONGEST_PRESIGN ].min)
      end
    end

    private

    def presigner = @presigner ||= Aws::S3::Presigner.new(client: client)
  end

  # Files under one folder, and a signed upload address that this app accepts
  # in place of S3 (Api::V1::MediaController#local_upload).
  class Local
    attr_reader :root

    def initialize(root)
      @root = Pathname(root)
    end

    def upload_target(key, content_type:, byte_size:)
      token = verifier.generate({ "key" => key, "content_type" => content_type }, expires_in: 15.minutes, purpose: :media_upload)
      { url: "/api/v1/media/uploads/#{token}", method: "PUT", headers: { "Content-Type" => content_type } }
    end

    # => { "key", "content_type" } for a valid upload address, or nil.
    def upload_claims(token)
      verifier.verified(token.to_s, purpose: :media_upload)
    end

    def write(key, data)
      path = path_for(key)
      FileUtils.mkdir_p(path.dirname)
      File.binwrite(path, data)
    end

    def head(key)
      path = path_for(key)
      path.file? ? { byte_size: path.size } : nil
    end

    def download(key, to:)
      FileUtils.cp(path_for(key), to)
    end

    def upload(key, path, content_type: nil, cache_control: nil)
      target = path_for(key)
      FileUtils.mkdir_p(target.dirname)
      FileUtils.cp(path, target)
    end

    def delete(*keys)
      keys.compact.uniq.each { |key| FileUtils.rm_f(path_for(key)) }
    end

    def copy(from, to, cache_control: nil)
      target = path_for(to)
      FileUtils.mkdir_p(target.dirname)
      FileUtils.cp(path_for(from), target)
    end

    # No CDN here.
    def invalidate(_keys) = nil

    # /media-dev/public/<token>/w640.webp (MediaDevController).
    def public_url(key) = "/media-dev/#{key.delete_prefix('media/')}"

    def private_url(key, expires_in:)
      "#{public_url(key)}?sig=#{verifier.generate(key, expires_in: expires_in, purpose: :media_read)}"
    end

    def readable?(key, sig)
      return true if key.start_with?("media/public/")

      verifier.verified(sig.to_s, purpose: :media_read) == key
    end

    def path_for(key)
      raise ArgumentError, "not a media key: #{key.inspect}" unless MediaStorage.valid_key?(key)

      root.join(key)
    end

    private

    # URL-safe, so the signed claim can sit in a path or a query string as is.
    def verifier
      @verifier ||= ActiveSupport::MessageVerifier.new(
        Rails.application.key_generator.generate_key("thinly media storage", 32),
        digest: "SHA256", serializer: JSON, url_safe: true
      )
    end
  end

  # Production without MEDIA_BUCKET: photos are switched off rather than
  # written to an instance's disk.
  class Unconfigured
    def method_missing(name, *)
      raise NotImplementedError, "MEDIA_BUCKET is not set: photos are switched off (#{name})"
    end

    def respond_to_missing?(*) = true
  end
end
