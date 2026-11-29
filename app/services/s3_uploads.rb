# Thin wrapper around aws-sdk-s3 for presigned direct-to-S3 uploads and reading
# objects back (e.g. to hand them to Claude vision). Reuses the same bucket and
# credentials as the existing CarrierWave/fog-aws setup.
#
# In development and test (UploadStorage.local?) the same calls keep the image
# on this machine instead: the upload address is a signed stand-in for S3's
# presigned PUT, and the image is served from /uploads/...
module S3Uploads
  module_function

  # content-type => extension for the image kinds we accept (and Claude supports)
  ALLOWED_TYPES = {
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/gif" => "gif",
    "image/webp" => "webp"
  }.freeze

  # The editor's own limit (onetime src/apis/uploads.js).
  MAX_BYTES = 5.megabytes

  # Every key presign hands out: uploads/ai_images/<user id>/<uuid>.<ext>
  KEY_FORMAT = %r{\Auploads/ai_images/(?<user_id>\d+)/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\.(?:jpg|png|gif|webp)\z}

  def bucket
    ENV["S3_BUCKET"].presence || Rails.application.credentials.dig(:s3_bucket)
  end

  def region
    ENV["AWS_REGION"].presence || Rails.application.credentials.dig(:aws_region)
  end

  def access_key_id
    ENV["AWS_ACCESS_KEY_ID"].presence || Rails.application.credentials.dig(:aws_access_key_id)
  end

  def secret_access_key
    ENV["AWS_SECRET_ACCESS_KEY"].presence || Rails.application.credentials.dig(:aws_secret_access_key)
  end

  def local? = UploadStorage.local?

  def configured?
    local? || [ bucket, region, access_key_id, secret_access_key ].all?(&:present?)
  end

  # A key presign gave this person. Anything else (another person's image, or
  # any other file in the bucket) is not theirs to read back.
  def own_key?(key, user_id)
    match = KEY_FORMAT.match(key.to_s)
    match.present? && match[:user_id] == user_id.to_s
  end

  def client
    @client ||= Aws::S3::Client.new(
      region: region,
      access_key_id: access_key_id,
      secret_access_key: secret_access_key
    )
  end

  def resource
    Aws::S3::Resource.new(client: client)
  end

  # Returns a presigned PUT url the browser uploads to directly, plus the public
  # url the object will be reachable at afterwards.
  def presign(content_type:, user_id:)
    ext = ALLOWED_TYPES[content_type]
    raise ArgumentError, "Unsupported image type" unless ext

    key = "uploads/ai_images/#{user_id}/#{SecureRandom.uuid}.#{ext}"
    return local_presign(key, content_type) if local?

    obj = resource.bucket(bucket).object(key)
    {
      key: key,
      # Public read is granted by a bucket policy on the uploads/ prefix (see README),
      # not a per-object ACL — aws-sdk does not sign `x-amz-acl` into presigned PUTs.
      upload_url: obj.presigned_url(:put, expires_in: 300, content_type: content_type),
      public_url: obj.public_url.to_s,
      content_type: content_type
    }
  end

  # Reads an object back and returns [base64_data, media_type].
  def read_base64(key)
    raise ArgumentError, "Not an uploaded image" unless KEY_FORMAT.match?(key.to_s)
    return [ Base64.strict_encode64(local_path(key).binread), media_type_for(key) ] if local?

    resp = client.get_object(bucket: bucket, key: key)
    media_type = resp.content_type.presence || media_type_for(key)
    [ Base64.strict_encode64(resp.body.read), media_type ]
  end

  def media_type_for(key)
    ALLOWED_TYPES.key(File.extname(key).delete(".").downcase) || "image/jpeg"
  end

  # ---- On this machine (development and test) ----

  def local_presign(key, content_type)
    token = local_verifier.generate({ "key" => key, "content_type" => content_type }, expires_in: 5.minutes, purpose: :page_image_upload)
    { key: key, upload_url: "/api/v1/uploads/local/#{token}", public_url: "/#{key}", content_type: content_type }
  end

  # => { "key", "content_type" } for a valid upload address, or nil.
  def local_claims(token)
    local_verifier.verified(token.to_s, purpose: :page_image_upload)
  end

  def local_write(key, data)
    path = local_path(key)
    FileUtils.mkdir_p(path.dirname)
    path.binwrite(data)
  end

  def local_path(key)
    raise ArgumentError, "Not an uploaded image" unless KEY_FORMAT.match?(key.to_s)

    UploadStorage.root.join(key)
  end

  def local_verifier
    @local_verifier ||= ActiveSupport::MessageVerifier.new(
      Rails.application.key_generator.generate_key("thinly page image uploads", 32),
      digest: "SHA256", serializer: JSON, url_safe: true
    )
  end
end
