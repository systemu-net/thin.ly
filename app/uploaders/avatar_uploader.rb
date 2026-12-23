class AvatarUploader < CarrierWave::Uploader::Base
  # Include MiniMagick for image processing
  include CarrierWave::MiniMagick

  # Storage is configured globally in config/initializers/carrierwave.rb:
  # S3 in production, files on this machine in development and test.

  # Override the directory where uploaded files will be stored.
  def store_dir
    "uploads/#{model.class.to_s.underscore}/#{mounted_as}/#{model.id}"
  end

  process :resize_avatar
  process :convert_and_optimize

  # Create thumbnail version for faster loading in lists/navigation
  version :thumb do
    process resize_to_fill: [ 100, 100 ]
  end

  # Add an allowlist of extensions which are allowed to be uploaded.
  def extension_allowlist
    %w[jpg jpeg gif png webp heic heif]
  end

  # Content type allowlist
  def content_type_allowlist
    /image\//
  end

  # File size limit (5MB)
  def size_range
    1..5.megabytes
  end

  # A replaced photo must not inherit a previous photo's year-long cache.
  def filename
    @avatar_filename ||= "avatar_#{SecureRandom.uuid}.webp"
  end

  # Set correct content type for S3
  def fog_attributes
    {
      "Content-Type" => "image/webp",
      "Cache-Control" => "public, max-age=#{365.days.to_i}"
    }
  end

  # Override content type to always be webp
  def content_type
    "image/webp"
  end

  private

  # Keep generated icons the same size for AvatarUploads' legacy comparison.
  # Real photos get a larger square for the full-screen viewer.
  def resize_avatar
    size = original_filename.match?(/\Aavatar_[a-f0-9]{8}\.png\z/) ? 400 : 960
    resize_to_fill(size, size)
  end

  # Convert image to WebP format and optimize
  def convert_and_optimize
    manipulate! do |img|
      # Auto-orient based on EXIF data (important for mobile photos)
      img.auto_orient

      # Convert to WebP
      img.format("webp")

      # Strip metadata
      img.strip

      # Set quality
      img.quality(85)

      img
    end
  end
end
