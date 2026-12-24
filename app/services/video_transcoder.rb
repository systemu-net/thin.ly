require "timeout"

# Only the normalized movie and its poster leave the worker. Force the MOV
# demuxer (no playlists or external references) even when probing the original.
class VideoTranscoder
  INPUT = %w[-v error -max_alloc 268435456 -protocol_whitelist file -f mov -enable_drefs 0 -threads 2].freeze
  INVALID = "Use an MP4 with H.264 or HEVC video, at most 4K and 90 seconds long.".freeze
  MAX_EDGE = 1280
  FRAME_INTERVAL = 2

  def initialize(source, dir)
    @source = source
    @dir = dir
  end

  def call
    raise MediaPipeline::Unreadable, INVALID unless File.size(@source).between?(16, MediaAsset::MAX_VIDEO_BYTES)

    probe(@source)
    output = File.join(@dir, "playback.mp4")
    # dar includes the input pixel aspect ratio. Fit the displayed picture
    # inside the limit, then round both dimensions to even pixels for H.264.
    height = "min(ih,#{MAX_EDGE}/max(1,dar))"
    scale = "scale='max(2,2*round(#{height}*dar/2))':'max(2,2*round(#{height}/2))',setsar=1"
    run("ffmpeg", "-nostdin", "-xerror", *INPUT, "-i", @source,
        "-map", "0:v:0", "-map", "0:a:0?", "-map_metadata", "-1", "-map_chapters", "-1",
        "-t", (MediaAsset::MAX_VIDEO_SECONDS + 1).to_s, "-vf", scale, "-fpsmax", "30",
        "-threads", "2", "-c:v", "libx264", "-preset", "veryfast", "-crf", "24",
        "-pix_fmt", "yuv420p", "-maxrate", "3500k", "-bufsize", "7000k",
        "-c:a", "aac", "-ac", "2", "-b:a", "128k", "-movflags", "+faststart", output)
    playback = probe(output)
    run("ffmpeg", "-nostdin", *INPUT, "-i", output, "-an", "-vf", "fps=1/#{FRAME_INTERVAL}:start_time=0:round=up",
        "-frames:v", (MediaAsset::MAX_VIDEO_SECONDS / FRAME_INTERVAL).to_s, "-threads", "1", File.join(@dir, "frame%03d.png"))
    frames = Dir.glob(File.join(@dir, "frame*.png")).sort
    raise MediaPipeline::Unreadable, INVALID if frames.empty?

    [ playback, frames ]
  end

  private

  def probe(path)
    json = run("ffprobe", *INPUT, "-show_entries",
      "stream=codec_type,codec_name,width,height,duration:format=duration:format_tags=major_brand", "-of", "json", path)
    info = JSON.parse(json)
    streams = info.fetch("streams")
    raise MediaPipeline::Unreadable, INVALID unless streams.size.between?(1, 2)
    video = streams.find { |s| s["codec_type"] == "video" }
    raise MediaPipeline::Unreadable, INVALID unless video
    width, height = video&.values_at("width", "height")
    seconds = info.dig("format", "duration").to_f
    valid = %w[isom iso2 iso3 iso4 iso5 iso6 mp41 mp42 avc1].include?(info.dig("format", "tags", "major_brand")) &&
      [ %w[video], %w[audio video] ].include?(streams.map { |s| s["codec_type"].to_s }.sort) &&
      %w[h264 hevc].include?(video["codec_name"]) && width.to_i.between?(100, 4096) && height.to_i.between?(100, 4096) &&
      width * height <= 4096 * 2160 && seconds.positive? && seconds <= MediaAsset::MAX_VIDEO_SECONDS &&
      streams.none? { |s| s["duration"].to_f > MediaAsset::MAX_VIDEO_SECONDS }
    raise MediaPipeline::Unreadable, INVALID unless valid

    { "path" => path, "width" => width, "height" => height, "duration_ms" => (seconds * 1000).round }
  rescue JSON::ParserError, KeyError
    raise MediaPipeline::Unreadable, INVALID
  end

  def run(*argv)
    Tempfile.create("probe", @dir) do |out|
      pid = Process.spawn(*argv, in: File::NULL, out: out, err: File::NULL, pgroup: true,
        rlimit_fsize: MediaAsset::MAX_VIDEO_BYTES, rlimit_cpu: 180)
      begin
        _, status = Timeout.timeout(180) { Process.wait2(pid) }
      rescue Timeout::Error
        raise MediaPipeline::Unreadable, INVALID
      ensure
        # Sidekiq can interrupt this job during a deployment.
        unless status
          begin
            Process.kill("KILL", -pid)
            Process.wait(pid)
          rescue Errno::ESRCH, Errno::ECHILD
            # The child already exited.
          end
        end
      end
      raise MediaPipeline::Unreadable, INVALID unless status.success?

      out.rewind
      out.read(64.kilobytes)
    end
  end
end
