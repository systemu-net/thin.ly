class BrandClaimExpiryJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 2

  def perform
    BrandClaim.due.find_each(&:expire!)
  end
end
