# A draft that goes out at a set time once its photos are ready
# (posts.schedule_when_ready_at). MCP's create_post leaves one when the photos
# it brought in from links are still being prepared, and reschedule_post when
# it's asked to schedule such a draft.
#
# Each photo that finishes (MediaProcessJob), and each review of a held photo,
# tries again. Once none is still on its way, the post is scheduled through
# PostComposer, so the usual rules hold: a time still to come, photos that are
# ready, and the plan's cap on posts waiting to go out. If it can't be (a photo
# couldn't be used, its time came first, the cap is full), it stays in drafts
# and its creator gets the "didn't go out" notice with the reason.
#
#   PendingSchedule.wait!(post, 2.hours.from_now)  # => :scheduled, :waiting or :draft
#   PendingSchedule.cancel!(post)                  # => true if one was waiting
module PendingSchedule
  # Photos still on their way. A held photo waits for its review.
  WAITING = %w[uploaded processing held].freeze

  module_function

  def wait!(post, at)
    post.update!(schedule_when_ready_at: at)
    attempt(post)
  end

  def cancel!(post)
    Post.where(id: post.id).where.not(schedule_when_ready_at: nil).update_all(schedule_when_ready_at: nil, updated_at: Time.current).positive?
  end

  def waiting_photos?(post) = post.photos.any? { |photo| WAITING.include?(photo.status) }

  # One of a post's photos is done (made ready, held, failed or reviewed).
  def photo_settled(asset)
    post_id = MediaAsset.where(id: asset.id).pick(:post_id)
    attempt(Post.find_by(id: post_id)) if post_id
  end

  # => :scheduled, :waiting (photos still on their way), :draft (it couldn't
  # be scheduled; the creator was told), or nil (nothing was waiting).
  def attempt(post)
    return nil unless post

    post.reload
    at = post.schedule_when_ready_at
    return nil unless at

    unless post.draft?
      cancel!(post)
      return nil
    end

    photos = post.photos.to_a
    return :waiting if photos.any? { |photo| WAITING.include?(photo.status) }
    # Two photos finishing together both get here; only one schedules it.
    return nil unless Post.where(id: post.id, schedule_when_ready_at: at).update_all(schedule_when_ready_at: nil) == 1

    begin
      schedule(post, photos, at)
    rescue StandardError
      # Trouble, not a reason to give up: the request goes back, so the next
      # try (MediaProcessJob's retry) schedules the post instead of leaving it
      # in drafts.
      Post.where(id: post.id, schedule_when_ready_at: nil).update_all(schedule_when_ready_at: at)
      raise
    end
  end

  def schedule(post, photos, at)
    post.reload
    problem = post.photo_problem(photos)
    return give_up(post, problem) if problem
    return give_up(post, "Its photos weren't ready in time.") if at <= Time.current

    PostComposer.new(post, user: post.user).call(status: "scheduled", scheduled_at: at.iso8601)
    :scheduled
  rescue PostComposer::Invalid => e
    give_up(post, e.message)
  end

  def give_up(post, reason)
    Notification.deliver!(recipient: post.user, kind: "post.not_published", subject: post, data: { "reason" => reason })
    :draft
  end
end
