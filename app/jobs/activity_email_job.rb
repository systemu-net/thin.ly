# Sends the email about new comments and replies when it's due
# (ActivityEmails decides when, and what goes in it).
class ActivityEmailJob
  include Sidekiq::Job
  sidekiq_options queue: :mailers, retry: 3

  def perform(user_id)
    user = User.find_by(id: user_id)
    ActivityEmails.deliver_due!(user) if user
  end
end
