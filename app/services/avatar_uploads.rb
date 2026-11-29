# Which accounts put a photo of their own on their page. Every account starts
# with a generated pattern for a photo (User#generate_default_avatar), stored
# under the same name an upload is, so an upload marks users.avatar_uploaded_at
# (Api::V1::UsersController#update_avatar) and Home's setup steps go by that
# mark (PageSetup). The mark exists since 2026-11-28; .backfill! sets it, once,
# for the photos uploaded before:
#
#   bin/rails thinly:photos:backfill
#
# The pattern is stored in the request that makes the account and an upload
# replaces the file later, so a file written well after the account was made
# is an upload. A pattern written again later (development's
# LocalUploads.rebuild! did that) is caught by making it afresh and comparing.
# Reads each candidate's file once (in production a HEAD on S3, and a GET for
# a file written late); writes nothing but the mark.
module AvatarUploads
  # The pattern is stored seconds after the account is made, in the same request.
  GRACE = 30.seconds

  module_function

  def backfill!(scope = User.all)
    result = { checked: 0, marked: 0, pattern: 0, missing: 0, failed: [] }
    candidates(scope).find_each do |user|
      result[:checked] += 1
      kind, written = verdict(user)
      case kind
      when :uploaded
        user.update_columns(avatar_uploaded_at: written)
        result[:marked] += 1
      when :pattern then result[:pattern] += 1
      when :missing then result[:missing] += 1
      end
    rescue StandardError => e
      result[:failed] << "user #{user.id} (#{e.class}: #{e.message})"
    end
    result
  end

  # Accounts with a stored photo and no mark that were saved again after
  # signup: an upload saves the account, so the others never uploaded one.
  def candidates(scope)
    scope.where(avatar_uploaded_at: nil).where.not(avatar: [ nil, "" ])
         .where("users.updated_at > users.created_at + (? * interval '1 second')", GRACE.to_i)
  end

  # [:uploaded, when it was stored] | [:pattern, nil] | [:missing, nil]
  def verdict(user)
    written = written_at(user.avatar)
    return [ :missing, nil ] unless written
    return [ :pattern, nil ] if written <= user.created_at + GRACE || pattern?(user)

    [ :uploaded, written ]
  end

  # When the stored file was last written: its time on this machine, or S3's
  # Last-Modified (one HEAD request).
  def written_at(uploader)
    file = uploader.file
    return nil unless file&.exists?
    return File.mtime(file.path) unless file.respond_to?(:attributes)

    value = file.attributes[:last_modified]
    value.is_a?(String) ? Time.zone.parse(value) : value
  end

  # Is the stored file the pattern itself? It's made afresh, through the same
  # uploader, and compared byte for byte.
  def pattern?(user)
    fresh = JdenticonGenerator.new(user.email).generate
    uploader = AvatarUploader.new(User.new(id: user.id), :avatar)
    uploader.cache!(fresh)
    uploader.file.read == user.avatar.file.read
  ensure
    fresh.tempfile.close! if fresh.respond_to?(:tempfile)
    discard_cached(uploader)
  end

  # Removes the fresh copy's cache folder, and nothing outside the cache.
  def discard_cached(uploader)
    path = uploader&.file&.path or return
    cache_root = File.expand_path(uploader.cache_dir.to_s, uploader.root.to_s)
    folder = File.dirname(File.expand_path(path))
    FileUtils.rm_rf(folder) if folder.start_with?("#{cache_root}/")
  end
end
