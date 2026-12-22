# A separate write-only, versioned Object Lock bucket. No read, signed URL,
# release or deletion path in the application. See the incident runbook.
class ChildSafety::Vault
  def initialize(client: nil)
    @client = client || Aws::S3::Client.new(region: "us-east-1")
  end

  def preserve!(incident, path)
    bucket = ENV.fetch("CHILD_SAFETY_BUCKET")
    raise ChildSafety::Unavailable if [ ENV["MEDIA_BUCKET"], ENV["S3_BUCKET"] ].include?(bucket)

    key = ENV.fetch("CHILD_SAFETY_KMS_KEY_ARN")
    File.open(path, "rb") do |io|
      response = @client.put_object(
        bucket: bucket, key: "incidents/#{incident.id}/source", body: io,
        content_type: "application/octet-stream", cache_control: "private, no-store",
        server_side_encryption: "aws:kms", ssekms_key_id: key,
        object_lock_legal_hold_status: "ON", checksum_algorithm: "SHA256",
        metadata: { "case" => incident.id.to_s, "asset" => incident.media_asset_id.to_s,
                    "uploader" => incident.user_id.to_s, "detected" => incident.created_at.utc.iso8601 }
      )
      # A retry after an ambiguous success creates a new protected version.
      raise ChildSafety::Unavailable if response.version_id.blank? || response.version_id == "null" ||
        response.server_side_encryption != "aws:kms" || response.ssekms_key_id != key
    end
  rescue StandardError
    raise ChildSafety::Unavailable, "Restricted preservation failed", cause: nil
  end
end
