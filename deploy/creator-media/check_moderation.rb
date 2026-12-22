# Run with Rails on an EB instance as the worker user. No customer files,
# database writes or S3 uploads. One Rekognition request per run.
abort "Run on the production worker." unless Rails.env.production?
checker = MediaModeration.current
abort "Expected Rekognition, not #{checker.class}." unless checker.is_a?(MediaModeration::Rekognition)

Dir.mktmpdir("media-check") do |dir|
  path = File.join(dir, "sample.webp")
  ImageProcessing::MiniMagick.convert_shim do |convert|
    convert.size("400x400")
    convert << "gradient:#183282-#aae9b1"
    convert << path
  end
  result = checker.check(path)
  abort "The synthetic sample was not accepted." unless result[:decision] == :ok
rescue Aws::Rekognition::Errors::AccessDeniedException
  abort "AccessDenied: the production worker needs rekognition:DetectModerationLabels. Keep uploads disabled."
end
puts "WebP conversion and Rekognition moderation passed."
