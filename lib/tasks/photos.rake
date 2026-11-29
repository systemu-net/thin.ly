# Photos uploaded before 2026-11-28 carry no mark (AvatarUploads), so Home's
# setup steps would ask those people for a photo they already have. Run once
# in each environment after deploying the avatar_uploaded_at column.
namespace :thinly do
  namespace :photos do
    desc "Mark the photos people uploaded before 2026-11-28 (reads each candidate's stored file once; S3 in production)"
    task backfill: :environment do
      result = AvatarUploads.backfill!
      puts "Accounts checked: #{result[:checked]}"
      puts "Marked as their own photo: #{result[:marked]}"
      puts "Still the starting pattern: #{result[:pattern]}"
      puts "File not found: #{result[:missing]}"
      result[:failed].each { |line| puts "Could not check #{line}" }
    end
  end
end
