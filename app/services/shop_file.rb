# Paid files never go through the public uploads prefix or the photo CDN.
# Use a new private key for each revision so existing purchases don't change.
class ShopFile
  Invalid = Class.new(StandardError)
  # Leave room for multipart headers under the 20 MiB proxy limit.
  MAX_BYTES = 20_000_000
  TYPES = {
    ".pdf" => "application/pdf", ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg",
    ".zip" => "application/zip", ".mp3" => "audio/mpeg", ".wav" => "audio/x-wav"
  }.freeze

  def self.attach!(record, upload)
    raise Invalid, "Private storage is unavailable." unless MediaStorage.configured?
    unless upload.is_a?(ActionDispatch::Http::UploadedFile) && upload.size.between?(1, MAX_BYTES)
      raise Invalid, "Choose a file up to 20 MB."
    end

    filename = ActiveStorage::Filename.new(upload.original_filename).sanitized
    mime = TYPES[File.extname(filename).downcase]
    unless filename.bytesize <= 200 && mime && Marcel::MimeType.for(upload.tempfile) == mime
      raise Invalid, "Choose a PDF, PNG, JPG, ZIP, MP3 or WAV with a matching extension and a short filename."
    end

    key = "media/private/shop#{SecureRandom.hex(24)}"
    record.assign_attributes(file_key: key, filename: filename)
    record.validate!
    MediaStorage.backend.upload(key, upload.path, content_type: "application/octet-stream", cache_control: "private, no-store")
    begin
      record.save!
    rescue StandardError
      MediaStorage.backend.delete(key)
      raise
    end
  end

  # Orders keep the revision they bought, so a file goes only once nothing points at it.
  def self.discard(key)
    return if key.blank? || ShopListing.exists?(file_key: key) || ShopOrder.exists?(file_key: key)

    MediaStorage.backend.delete(key)
  end

  def self.read(key)
    Tempfile.create("purchase", binmode: true) do |file|
      MediaStorage.backend.download(key, to: file.path)
      file.read
    end
  end
end
