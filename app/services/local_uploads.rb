# Development kept avatars and QR codes in the real S3 bucket until 2026-11-27.
# They are kept on this machine now (UploadStorage), so records made before the
# switch point at files that are not here. This makes them again, locally: the
# default avatar from the account's email, and the QR code from its link.
# Nothing is read from or written to S3.
#
#   bin/rails thinly:dev:rebuild_uploads
module LocalUploads
  module_function

  def rebuild!
    unless UploadStorage.local? && AvatarUploader.storage == CarrierWave::Storage::File
      raise "Uploads are not kept on this machine here, so there is nothing to rebuild."
    end

    result = { avatars: 0, qr_codes: 0, failed: [] }

    User.where.not(avatar: [ nil, "" ]).find_each do |user|
      next if File.exist?(user.avatar.path.to_s)

      remake(user, :avatar, JdenticonGenerator.new(user.email).generate)
      result[:avatars] += 1
    rescue StandardError => e
      result[:failed] << "the avatar of user #{user.id} (#{e.message})"
    end

    QrCode.includes(:link).find_each do |qr|
      next if File.exist?(qr.image.path.to_s)

      remake(qr, :image, QrGenerator.new(nil, qr.link.lookup_code, qr.user_id).qr_code_svg)
      result[:qr_codes] += 1
    rescue StandardError => e
      result[:failed] << "QR code #{qr.id} (#{e.message})"
    end

    result
  end

  # Stores the file without saving the record (no callbacks, no other changes),
  # then points the record at it if its name changed (old QR codes were PNGs).
  def remake(record, column, file)
    uploader = record.public_send(column)
    uploader.store!(file)
    record.update_column(column, uploader.identifier) unless record.read_attribute(column) == uploader.identifier
  ensure
    file.tempfile.close! if file.respond_to?(:tempfile)
  end
end
