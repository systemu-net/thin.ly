# A stable cursor for lists ordered by (time, id): comments, followers,
# saved posts and the following feed. Opaque to the client; a cursor that
# isn't ours reads as no cursor.
module CursorPaging
  module_function

  def encode(time, id)
    Base64.urlsafe_encode64("#{time.utc.iso8601(6)}|#{id}", padding: false)
  end

  # => [time, id], or nil.
  def decode(cursor)
    return nil if cursor.blank?

    time, id = Base64.urlsafe_decode64(cursor.to_s).split("|", 2)
    [ Time.iso8601(time), Integer(id) ]
  rescue ArgumentError, TypeError
    nil
  end

  # `rows` holds one more than a page. => [page, next_cursor]
  def page(rows, limit)
    more = rows.size > limit
    rows = rows.first(limit)
    [ rows, more ? yield(rows.last) : nil ]
  end
end
