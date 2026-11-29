# Development only. See app/services/local_uploads.rb.
namespace :thinly do
  namespace :dev do
    desc "Make again, on this machine, the avatars and QR codes development used to keep in S3"
    task rebuild_uploads: :environment do
      abort "Development only." unless Rails.env.development?
      abort "UPLOADS_STORAGE=s3 is set, so uploads go to the real bucket here. Nothing to do." unless UploadStorage.local?

      result = LocalUploads.rebuild!
      puts "Avatars made: #{result[:avatars]}"
      puts "QR codes made: #{result[:qr_codes]}"
      result[:failed].each { |line| puts "Could not make #{line}" }
    end
  end
end
