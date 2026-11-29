# One Idempotency-Key a client sent when creating a post or a photo through
# the API (IdempotentRequests). The first request with a key claims it and,
# when it succeeds, keeps its answer; a retry with the same key and the same
# request gets that answer again instead of making a second post.
#
# Keys belong to the person who sent them, per endpoint (`scope`), and last a
# day. A request that fails keeps nothing, so it can be retried with the same
# key.
class IdempotencyKey < ApplicationRecord
  LIFETIME = 24.hours
  # A request still holding its key after this was cut off (a deploy, a
  # crash); its key is free again.
  ABANDONED_AFTER = 2.minutes
  MAX_LENGTH = 255

  belongs_to :user

  scope :expired, -> { where(created_at: ...LIFETIME.ago) }

  # => [:new, key] for a key nobody has used (claimed for this request),
  #    [:replay, key] for one whose first request succeeded with the same request,
  #    [:mismatch, key] for one used with a different request,
  #    [:in_progress, key] while the first request is still being answered.
  def self.claim(user:, scope:, key:, fingerprint:)
    where(user_id: user.id).expired.delete_all
    where(user_id: user.id, scope: scope, key: key, response_status: nil).where(created_at: ...ABANDONED_AFTER.ago).delete_all

    2.times do
      inserted = insert({ user_id: user.id, scope: scope, key: key, fingerprint: fingerprint },
                        unique_by: %i[user_id scope key], returning: %w[id])
      return [ :new, find(inserted.rows.first.first) ] if inserted.rows.any?

      existing = find_by(user_id: user.id, scope: scope, key: key)
      next unless existing # finished and let go between the two statements; try again

      return [ :mismatch, existing ] unless existing.fingerprint == fingerprint
      return [ :in_progress, existing ] if existing.response_status.nil?

      return [ :replay, existing ]
    end
    [ :in_progress, nil ]
  end

  def remember!(status, body)
    update_columns(response_status: status, response_body: body.to_s, updated_at: Time.current)
  end
end
