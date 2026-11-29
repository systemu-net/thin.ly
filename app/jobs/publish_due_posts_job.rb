# Every minute (config/schedule.yml): publishes scheduled posts whose time has
# come. A post that can't go out (say a photo is waiting for review) goes back
# to the creator's drafts and they get a notice, rather than retrying forever.
#
# Each run that finishes leaves a beat (JobHeartbeat). GET /up/jobs answers 503
# when the beats stop (JobsCheck), which is how anyone hears that Sidekiq has
# stopped running jobs.
class PublishDuePostsJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 1

  def perform
    Post.due.includes(:profile, :photos).find_each do |post|
      post.publish!(at: post.scheduled_at)
    rescue ActiveRecord::RecordInvalid => e
      Post.where(id: post.id, status: "scheduled").update_all(status: "draft", scheduled_at: nil, updated_at: Time.current)
      Notification.deliver!(recipient: post.user, kind: "post.not_published", subject: post,
                            data: { "reason" => e.record.errors.full_messages.to_sentence.presence || "It couldn't be published." })
      Rails.logger.info("[PublishDuePostsJob] post #{post.id} back to drafts: #{e.message}")
    end
    JobHeartbeat.beat!(JobsCheck::PUBLISHER)
  end
end
