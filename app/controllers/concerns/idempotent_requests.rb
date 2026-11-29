# The Idempotency-Key header, for API clients creating posts and photos
# (IdempotencyKey). A request without the header is handled as usual.
#
#   include IdempotentRequests
#   idempotent :create
#
# With the header:
#   * the first request with a key is handled, and when it succeeds its answer
#     is kept for a day;
#   * a retry with the same key and the same body gets that answer again,
#     marked `Idempotent-Replayed: true`, and nothing new is made;
#   * the same key with a different body is refused (422);
#   * a retry while the first is still being handled gets 409.
#
# The callbacks declared before `idempotent` (signing in, posts switched on)
# run first; the ones declared after it, such as a rate limit, run only for a
# request that isn't a replay.
module IdempotentRequests
  extend ActiveSupport::Concern

  HEADER = "Idempotency-Key".freeze

  class_methods do
    def idempotent(*actions)
      around_action :answer_idempotently, only: actions
    end
  end

  private

  def answer_idempotently
    key = request.headers[HEADER].to_s.strip
    return yield if key.empty? || current_user.nil?

    if key.length > IdempotencyKey::MAX_LENGTH
      return render json: { error: "#{HEADER} can be up to #{IdempotencyKey::MAX_LENGTH} characters." }, status: :unprocessable_content
    end

    state, record = IdempotencyKey.claim(user: current_user, scope: "#{controller_path}##{action_name}", key: key,
                                         fingerprint: request_fingerprint)
    case state
    when :replay
      response.set_header("Idempotent-Replayed", "true")
      return render body: record.response_body, status: record.response_status, content_type: "application/json"
    when :mismatch
      return render json: { error: "This #{HEADER} was already used for a different request. Send a new key with a new request." },
                    status: :unprocessable_content
    when :in_progress
      return render json: { error: "A request with this #{HEADER} is still being handled. Try again in a moment." }, status: :conflict
    end

    finished = false
    begin
      yield
      finished = true
    ensure
      finished && response.successful? ? record.remember!(response.status, response.body) : record.delete
    end
  end

  # What was asked, the same however the client ordered its JSON.
  def request_fingerprint
    Digest::SHA256.hexdigest(canonical(params.to_unsafe_h.except("controller", "action", "format")).to_json)
  end

  def canonical(value)
    case value
    when Hash then value.sort_by { |name, _| name.to_s }.to_h { |name, inner| [ name.to_s, canonical(inner) ] }
    when Array then value.map { |inner| canonical(inner) }
    else value
    end
  end
end
