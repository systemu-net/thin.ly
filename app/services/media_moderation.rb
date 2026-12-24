# Looks at each processed photo before anyone else can (CREATOR_PAGES.md §9).
# `check(path)` answers :ok or :hold, or { decision:, labels: } when the
# service says why; a held photo waits for a person (Team → Reports → Photos).
#
#   MEDIA_MODERATION=rekognition   Amazon Rekognition (production's default)
#   MEDIA_MODERATION=off           local use only; production intake closes
#
# Development and test let everything through, so local work never calls AWS.
# In the manual pilot, these labels inform review but never release a photo.
module MediaModeration
  module_function

  def current
    @current ||= build
  end

  # Specs install a stand-in; nil rebuilds the default.
  def current=(value)
    @current = value
  end

  def build(env: Rails.env, setting: ENV["MEDIA_MODERATION"])
    return Rekognition.new if env.to_s == "production"

    choice = setting.to_s.strip.downcase
    return AllowAll.new if choice.empty? || choice == "off" || UploadStorage.local?(env: env)

    Rekognition.new
  end

  class AllowAll
    def check(_path) = :ok
  end

  # Amazon Rekognition content moderation. A photo is held when any label in
  # HOLD — or under one — comes back at MIN_CONFIDENCE or more. If AWS can't
  # be reached this raises, the job retries, and the photo stays unseen.
  class Rekognition
    HOLD = [
      "Explicit", "Explicit Nudity", "Non-Explicit Nudity of Intimate parts and Kissing",
      "Violence", "Visually Disturbing", "Hate Symbols"
    ].freeze
    MIN_CONFIDENCE = 80.0
    # Rekognition reads JPEG and PNG, up to 5 MB as bytes.
    EDGE = 1600

    def initialize(client: nil)
      @client = client
    end

    def check(path)
      bytes = jpeg(path)
      unless client.config.region == "us-east-1"
        raise ChildSafety::Unavailable, "Rekognition budget requires us-east-1 pricing"
      end
      RekognitionUsage.reserve!
      response = client.detect_moderation_labels(image: { bytes: bytes }, min_confidence: 50)
      unless response.moderation_labels.is_a?(Array) && response.moderation_model_version.present?
        raise ChildSafety::Unavailable, "Incomplete Rekognition result"
      end
      labels = response.moderation_labels.map do |label|
        unless label.name.present? && label.confidence.is_a?(Numeric) && label.confidence.between?(0, 100)
          raise ChildSafety::Unavailable, "Invalid Rekognition label"
        end

        { "name" => label.name, "parent" => label.parent_name.presence, "confidence" => label.confidence.to_f.round(1) }.compact
      end
      hold = labels.any? do |label|
        label["confidence"] >= MIN_CONFIDENCE && (HOLD.include?(label["name"]) || HOLD.include?(label["parent"]))
      end
      { decision: hold ? :hold : :ok, labels: labels }
    end

    private

    def client
      # Sidekiq retries pass through the counter again. SDK retries would bypass it.
      @client ||= Aws::Rekognition::Client.new(
        region: ENV["MEDIA_REGION"].presence || S3Uploads.region.presence || "us-east-1",
        retry_mode: "standard", max_attempts: 1
      )
    end

    def jpeg(path)
      Tempfile.create([ "moderation", ".jpg" ]) do |file|
        ImageProcessing::MiniMagick.source(path)
                                   .loader(loader: "webp", auto_orient: false)
                                   .resize_to_limit(EDGE, EDGE)
                                   .saver(quality: 85)
                                   .convert("jpg")
                                   .call(destination: file.path)
        File.binread(file.path)
      end
    end
  end
end
