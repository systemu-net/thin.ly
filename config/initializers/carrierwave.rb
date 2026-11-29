# frozen_string_literal: true

# Where uploaded files are kept: avatars and QR codes (CarrierWave, below),
# page-builder images (S3Uploads) and creator-page photos (MediaStorage).
#
# Production: the real S3 buckets.
# Development: this machine. Files go under public/uploads and are served at
#   /uploads/... Development used to write to the real bucket, and its keys come
#   from local ids, so a local account or QR code could land on, or replace, a
#   production customer's file. UPLOADS_STORAGE=s3 opts back into the real
#   buckets for a deliberate check.
# Test: tmp/uploads-test, so test runs never mix with development files.
module UploadStorage
  module_function

  def local?(env: Rails.env, setting: ENV["UPLOADS_STORAGE"])
    case env.to_s
    when "test" then true
    when "development" then !setting.to_s.strip.casecmp?("s3")
    else false
    end
  end

  def root(env: Rails.env)
    Rails.root.join(env.to_s == "test" ? "tmp/uploads-test" : "public")
  end
end

if UploadStorage.local?
  CarrierWave.configure do |config|
    config.storage = :file
    config.root = UploadStorage.root.to_s
    if Rails.env.test?
      config.enable_processing = false
      config.skip_ssrf_protection = true
    end
  end
else
  warn "[uploads] UPLOADS_STORAGE=s3: development is writing to the real S3 bucket." if Rails.env.development?

  CarrierWave.configure do |config|
    config.fog_credentials = {
      provider: "AWS",
      aws_access_key_id: ENV["AWS_ACCESS_KEY_ID"] || Rails.application.credentials.fetch(:aws_access_key_id),
      aws_secret_access_key: ENV["AWS_SECRET_ACCESS_KEY"] || Rails.application.credentials.fetch(:aws_secret_access_key),
      region: ENV["AWS_REGION"] || Rails.application.credentials.fetch(:aws_region)
    }
    config.fog_use_ssl_for_aws = true
    config.storage = :fog
    config.fog_directory = ENV["S3_BUCKET"] || Rails.application.credentials.fetch(:s3_bucket)
    config.fog_attributes = {
      "Cache-Control" => "max-age=#{365.days.to_i}",
      "Expires" => 1.year.from_now.httpdate
    }
  end
end
