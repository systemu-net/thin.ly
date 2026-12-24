namespace :thinly do
  namespace :videos do
    desc "Test the worker's MP4 tools using a local file (no network or uploads)"
    task check: :environment do
      input = ENV.fetch("VIDEO_FILE")
      abort "Choose a local MP4" unless File.file?(input)
      Dir.mktmpdir("video-check") do |dir|
        source = File.join(dir, "source")
        FileUtils.cp(input, source)
        playback, samples = VideoTranscoder.new(source, dir).call
        poster = File.join(dir, "poster.webp")
        ImageProcessing::MiniMagick.source(samples.first).convert("webp").call(destination: poster)
        puts "Video tools OK: #{playback['width']}x#{playback['height']}, #{playback['duration_ms']} ms, #{samples.size} frames, WebP poster"
      end
    end
  end
end
