# Turns an uploaded original into what a creator page shows
# (CREATOR_PAGES.md §9):
#
#   master      upright, ≤ 2560 px, every bit of metadata gone except the
#               colour profile (EXIF — including GPS location — XMP, IPTC,
#               comments)
#   w320…w1440  WebP widths for `srcset`, made from the master
#   grid        the 4:5 tile, cropped around the focal point (centre by default)
#   placeholder a ~16 px blurred WebP as a data URI, shown while the rest loads
#
# Held pilot originals stay private until a decision so a responder can preserve
# evidence. Reviewers only receive a normalized, metadata-stripped variant.
#
# ImageMagick reads untrusted files here, so the reader is chosen from the
# file's own first bytes (never its name or claimed type), and
# config/initializers/mini_magick.rb caps size, memory and time.
class MediaPipeline
  class Unreadable < StandardError; end

  MASTER_EDGE = 2560
  MASTER_QUALITY = 90
  QUALITY = 78
  PLACEHOLDER_EDGE = 16
  CACHE_FOREVER = "public, max-age=31536000, immutable".freeze
  CACHE_PRIVATE = "private, max-age=3600".freeze

  # First bytes → ImageMagick reader.
  def self.sniff(path) = sniff_bytes(File.binread(path, 16))

  # The same, for the first 16 bytes themselves (MediaImport looks before it
  # has the whole file).
  def self.sniff_bytes(bytes)
    head = bytes.to_s.b
    return "jpeg" if head.start_with?("\xFF\xD8\xFF".b)
    return "png" if head.start_with?("\x89PNG\r\n\x1A\n".b)
    return "gif" if head.start_with?("GIF87a", "GIF89a")
    return "webp" if head.start_with?("RIFF") && head[8, 4] == "WEBP"
    return "heic" if head[4, 4] == "ftyp" && %w[heic heix hevc hevx mif1 msf1 heif].include?(head[8, 4])

    nil
  end

  def initialize(asset, storage: MediaStorage.backend, moderation: MediaModeration.current)
    @asset = asset
    @storage = storage
    @moderation = moderation
  end

  def call
    raise ChildSafety::Unavailable, "Photo processing paused" unless asset.processing_allowed?
    if moderation.is_a?(MediaModeration::Rekognition) && !RekognitionUsage.available?
      raise RekognitionUsage::Exhausted, RekognitionUsage::PAUSED
    end

    asset.update!(status: "processing", error: nil)
    Dir.mktmpdir("media") do |dir|
      source = File.join(dir, "source")
      storage.download(asset.upload_key, to: source)
      if asset.video?
        playback, samples = VideoTranscoder.new(source, dir).call
        if moderation.is_a?(MediaModeration::Rekognition) && !RekognitionUsage.available?(samples.size)
          raise RekognitionUsage::Exhausted, RekognitionUsage::PAUSED
        end
        frames = samples.map.with_index do |sample, i|
          path = File.join(dir, "sample#{i}.webp")
          make_master(sample, "png", path)
          path
        end
        master = frames[frames.size / 4]
      else
        reader = self.class.sniff(source)
        raise Unreadable, "This file isn't a photo we can read. Try a JPEG, PNG, WebP or HEIC." unless reader

        master = File.join(dir, "master.webp")
        make_master(source, reader, master)
        frames = [ master ]
      end
      width, height = dimensions(master)

      if Rails.env.production? && [ width, height ].min < 100
        raise Unreadable, "Use a photo at least 100 pixels wide and tall."
      end
      results = frames.map do |frame|
        safety = ChildSafety.check(frame)
        if safety.is_a?(ChildSafety::Signal)
          incident = MediaSafetyCase.open!(asset, safety)
          incident.respond!(storage: storage, source: source)
          return MediaAsset.find_by(id: asset.id)
        end
        raise ChildSafety::Unavailable, "Invalid photo check" unless %i[clear hold manual_review not_run].include?(safety)
        raise ChildSafety::Unavailable, "Unexpected photo check for policy" unless asset.valid_safety_decision?(safety.to_s)
        if Rails.env.production? && !moderation.is_a?(MediaModeration::Rekognition)
          raise ChildSafety::Unavailable, "Rekognition required"
        end
        decision, labels = verdict_of(moderation.check(frame))
        raise ChildSafety::Unavailable, "Invalid moderation result" unless %i[ok hold].include?(decision)

        [ safety, decision, labels ]
      end
      safety = results.any? { |s,| s == :hold } ? :hold : results.first.first
      decision = results.any? { |_, d,| d == :hold } ? :hold : :ok
      labels = if asset.video?
        results.flat_map { |_, _, list| Array(list) }.group_by { |label| label["name"] }
          .values.map { |group| group.max_by { |label| label["confidence"] } }
      else
        results.first.last
      end
      audit = { "labels" => labels, "by" => moderation.class.name&.demodulize, "at" => Time.current.iso8601 }.compact
      audit["sampled_frames"] = frames.size if asset.video?
      if asset.pilot?
        audit.merge!(asset.moderation.slice("review_mode", "auto_eligible", "launch_reviewer_id"))
        audit.merge!("rekognition_decision" => decision.to_s, "child_safety_decision" => safety.to_s)
      end
      # Only Creator Launch accepts sampled frames for automatic video approval.
      # The creator's eligibility is rechecked under the asset lock below.
      decision = :hold if safety == :hold || asset.manual_review?
      decision = :hold if asset.video? && Rails.env.production? && !ChildSafety.creator_launch?

      variants = { "master" => { "path" => master, "width" => width, "height" => height } }
      variants["playback"] = playback if playback
      MediaAsset::WIDTHS.each do |target|
        next if target > width && target != MediaAsset::WIDTHS.first

        path = File.join(dir, "w#{target}.webp")
        resize(master, path, target)
        w, h = dimensions(path)
        variants["w#{target}"] = { "path" => path, "width" => w, "height" => h }
      end
      grid = File.join(dir, "grid.webp")
      make_grid(master, grid, width, height)
      variants["grid"] = { "path" => grid, "width" => MediaAsset::GRID[0], "height" => MediaAsset::GRID[1] }

      preview = placeholder(master)
      color = dominant_color(master)
      # A deletion or audience change can commit during the provider checks.
      # Only hold the row lock for the final placement, not image processing.
      asset.with_lock do
        raise ChildSafety::Unavailable, "Photo processing paused" unless asset.processing_allowed?

        if asset.auto_pilot?
          trusted = asset.trusted_for_release?
          decision = :hold unless trusted
          audit["auto_approved"] = decision == :ok
        end
        stored = store(variants, held: decision == :hold)
        asset.update!(
          status: decision == :hold ? "held" : "ready",
          width: width, height: height,
          variants: stored,
          placeholder: preview,
          dominant_color: color,
          moderation: audit.merge("decision" => decision.to_s),
          processed_at: Time.current
        )
      end
    end
    storage.delete(asset.upload_key) unless asset.pilot?
    asset
  rescue ActiveRecord::RecordNotFound => e
    raise unless e.model == MediaAsset.name

    # Deletion recorded the cleanup; don't create variants or remove evidence.
    nil
  rescue Unreadable, RekognitionUsage::Exhausted, MiniMagick::Error, MiniMagick::Invalid => e
    message = case e
    when Unreadable, RekognitionUsage::Exhausted then e.message
    else "We couldn't process this photo. It may be damaged or too large."
    end
    Rails.logger.info("[media #{asset.id}] failed: #{e.class}")
    asset.update!(status: "failed", error: message)
    storage.delete(asset.upload_key)
    asset
  end

  # A new grid tile around the photo's current focal point (the composer moved
  # it), under a new name so no browser or CDN keeps showing the old cut.
  def recrop!
    master = asset.variants["master"]
    raise ArgumentError, "This photo isn't ready yet." unless asset.ready? && master

    Dir.mktmpdir("recrop") do |dir|
      source = File.join(dir, "master.webp")
      storage.download(master["key"], to: source)
      grid = File.join(dir, "grid.webp")
      make_grid(source, grid, master["width"], master["height"])

      asset.with_lock do
        key = asset.variant_key("grid#{SecureRandom.alphanumeric(8).downcase}")
        storage.upload(key, grid, content_type: "image/webp", cache_control: asset.private? ? CACHE_PRIVATE : CACHE_FOREVER)
        old = asset.variants.dig("grid", "key")
        tile_w, tile_h = MediaAsset::GRID
        asset.update!(variants: asset.variants.merge("grid" => { "key" => key, "width" => tile_w, "height" => tile_h, "bytes" => File.size(grid) }))
        storage.delete(old) if old && old != key
      end
    end
    asset
  end

  private

  attr_reader :asset, :storage, :moderation

  def magick = ImageProcessing::MiniMagick

  # A moderation answer is :ok or :hold, or { decision:, labels: } when the
  # service says why.
  def verdict_of(answer)
    return [ answer[:decision], answer[:labels] ] if answer.is_a?(Hash)

    [ answer, nil ]
  end

  # Upright, first frame only, at most MASTER_EDGE, colour profile kept and
  # every other profile and comment dropped.
  def make_master(source, reader, master)
    magick.source(source)
          .loader(loader: reader, page: 0)
          .resize_to_limit(MASTER_EDGE, MASTER_EDGE)
          .custom { |cmd| strip_metadata(cmd) }
          .saver(quality: MASTER_QUALITY)
          .convert("webp")
          .call(destination: master)
  end

  def resize(master, path, width)
    magick.source(master)
          .loader(loader: "webp", auto_orient: false)
          .resize_to_limit(width, nil)
          .custom { |cmd| strip_metadata(cmd) }
          .saver(quality: QUALITY)
          .convert("webp")
          .call(destination: path)
  end

  # The 4:5 tile, cut around the focal point (0..1 from the top-left; the
  # composer sets it in phase 2, the centre until then).
  def make_grid(master, path, width, height)
    tile_w, tile_h = MediaAsset::GRID
    scale = [ tile_w.to_f / width, tile_h.to_f / height ].max
    scaled_w = (width * scale).ceil
    scaled_h = (height * scale).ceil
    # The latest focal point: the creator may have moved it while this ran.
    crop = MediaAsset.where(id: asset.id).pick(:crop) || asset.crop
    focal_x = crop.fetch("focal_x", 0.5).to_f.clamp(0.0, 1.0)
    focal_y = crop.fetch("focal_y", 0.5).to_f.clamp(0.0, 1.0)
    offset_x = (scaled_w * focal_x - tile_w / 2.0).round.clamp(0, scaled_w - tile_w)
    offset_y = (scaled_h * focal_y - tile_h / 2.0).round.clamp(0, scaled_h - tile_h)

    magick.source(master)
          .loader(loader: "webp", auto_orient: false)
          .resize("#{scaled_w}x#{scaled_h}!")
          .crop("#{tile_w}x#{tile_h}+#{offset_x}+#{offset_y}")
          .custom { |cmd| cmd.repage.+; strip_metadata(cmd) }
          .saver(quality: QUALITY)
          .convert("webp")
          .call(destination: path)
  end

  def strip_metadata(cmd)
    cmd.profile.+("!icc,*")
    cmd.set("comment", "")
  end

  def dimensions(path)
    output = MiniMagick.identify do |identify|
      identify.ping
      identify.format("%w %h")
      identify << "webp:#{path}[0]"
    end
    output.split.map(&:to_i)
  end

  def placeholder(master)
    Tempfile.create([ "placeholder", ".webp" ]) do |file|
      magick.source(master)
            .loader(loader: "webp", auto_orient: false)
            .resize_to_limit(PLACEHOLDER_EDGE, PLACEHOLDER_EDGE)
            .custom { |cmd| cmd.strip }
            .saver(quality: 40)
            .convert("webp")
            .call(destination: file.path)
      "data:image/webp;base64,#{Base64.strict_encode64(File.binread(file.path))}"
    end
  end

  def dominant_color(master)
    output = ImageProcessing::MiniMagick.convert_shim do |convert|
      convert << "webp:#{master}"
      convert.resize("1x1!")
      convert.format("%[hex:p{0,0}]")
      convert << "info:"
    end
    hex = output.to_s.strip.first(6)
    hex.match?(/\A\h{6}\z/) ? "##{hex.downcase}" : nil
  end

  # Uploads every size under the asset's visibility and records what is there.
  def store(variants, held:)
    restricted = held || asset.private?
    cache = held ? "private, no-store" : (restricted ? CACHE_PRIVATE : CACHE_FOREVER)
    variants.to_h do |name, file|
      key = asset.variant_key(name, prefix: restricted ? "private" : "public")
      type = name == "playback" ? MediaAsset::VIDEO_TYPE : "image/webp"
      storage.upload(key, file["path"], content_type: type, cache_control: cache)
      [ name, file.except("path").merge("key" => key, "bytes" => File.size(file["path"])) ]
    end
  end
end
