# Takes a removed customer domain's tenant off the HTTPS edge. CloudFront deletes
# only a disabled tenant, so the first run disables it and a later run deletes
# it. Each run that isn't finished books the next one a few minutes later.
# CustomDomain#release_edge enqueues it; CustomDomains::Edge does the work.
class CustomDomainEdgeReleaseJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 0

  WAIT = 5.minutes
  TRIES = 36 # three hours of tries, then a person looks

  def perform(edge_id, attempt = 1)
    return if CustomDomains::Edge.current.release(edge_id) == :done

    if attempt >= TRIES
      Rails.logger.error("[CustomDomains] edge tenant #{edge_id} still there after #{attempt} tries — remove it in the CloudFront console")
      return
    end

    self.class.perform_in(WAIT, edge_id, attempt + 1)
  end
end
