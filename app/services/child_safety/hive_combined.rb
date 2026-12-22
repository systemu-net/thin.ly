require "net/http"

# Enterprise Combined project only. Never submit a source URL, original file
# name, account details or the original with its location metadata.
class ChildSafety::HiveCombined
  ENDPOINT = URI("https://api.thehive.ai/api/v2/task/sync").freeze
  Signal = Data.define(:kind, :reference)

  def initialize(key: ENV.fetch("HIVE_CSA_API_KEY"), project: ENV.fetch("HIVE_CSA_PROJECT_ID"))
    @key = key
    @project = project
  end

  def check(path)
    response = submit(path)
    raise ChildSafety::Unavailable unless response.code == "200"

    verdict(JSON.parse(response.body))
  rescue StandardError
    # Do not put response bodies, provider data or credentials in Sidekiq.
    raise ChildSafety::Unavailable, "Photo check unavailable", cause: nil
  end

  private

  def submit(path)
    request = Net::HTTP::Post.new(ENDPOINT)
    request["Authorization"] = "Token #{@key}"
    request["Accept"] = "application/json"
    http = Net::HTTP.new(ENDPOINT.host, ENDPOINT.port, nil)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.open_timeout = http.ssl_timeout = 5
    http.read_timeout = http.write_timeout = 15
    http.max_retries = 0
    File.open(path, "rb") do |io|
      request.set_form([ [ "media", io, { filename: "image.webp", content_type: "image/webp" } ] ], "multipart/form-data")
      http.request(request)
    end
  end

  def verdict(result)
    entries = result.fetch("status")
    raise ChildSafety::Unavailable unless entries.is_a?(Array) && entries.size == 1

    entry = entries.first
    status = entry.fetch("status")
    raise ChildSafety::Unavailable unless status["code"] == 200 && status["message"] == "SUCCESS"

    response = entry.fetch("response")
    input = response.fetch("input")
    reference = input.fetch("id").to_s
    raise ChildSafety::Unavailable unless input.fetch("project_id").to_s == @project && reference.match?(/\A[\w-]{1,128}\z/)

    output = response.fetch("output")
    file = output.fetch("file")
    reasons = file.fetch("reasons")
    hashes = output.fetch("hashes")
    raise ChildSafety::Unavailable unless file["fileType"] == "image" && reasons.is_a?(Array) && hashes.is_a?(Array)

    # Matches skip the classifier. Never special-case a "test" match.
    return Signal.new(:match, reference) if hashes.any? || reasons.include?("matched")
    return Signal.new(:classifier, reference) if reasons.include?("csam")
    raise ChildSafety::Unavailable unless reasons.empty? && hashes.empty?

    scores = file.fetch("classifierPrediction").fetch("csam_classifier")
    child, adult, other = values = scores.values_at("csam", "pornography", "other")
    raise ChildSafety::Unavailable unless values.all? { |n| n.is_a?(Numeric) && n.between?(0, 1) } && (values.sum - 1).abs < 0.001
    return Signal.new(:classifier, reference) if child >= [ adult, other ].max

    adult >= other ? :hold : :clear
  end
end
