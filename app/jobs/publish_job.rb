require "sidekiq"

class PublishJob
  include Sidekiq::Job
  queue_as :default

  # Drain jobs enqueued before the landing-page builder was retired.
  def perform(_lookup_code); end
end
