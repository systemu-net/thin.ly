# Daily (config/schedule.yml): keeps thin.ly's cut of each membership in step
# with the creator's plan (CREATOR_PAGES.md §10, the fee ladder). A creator who
# moves up to a plan with a lower fee keeps more from their existing members
# from the next renewal, not only from new ones.
class MembershipFeeSyncJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 2

  def perform
    Membership.current.where.not(stripe_subscription_id: nil).includes(profile: { user: :creator_account }).find_each do |membership|
      creator = membership.profile.user
      account = creator.creator_account
      bps = PlanEntitlements.support_fee(creator)[:bps]
      next if account.nil? || membership.platform_fee_bps == bps

      Stripe::Subscription.update(
        membership.stripe_subscription_id,
        { application_fee_percent: bps.positive? ? (bps / 100.0).round(2) : "" },
        { stripe_account: account.stripe_account_id }
      )
      membership.update_columns(platform_fee_bps: bps, updated_at: Time.current)
    rescue Stripe::StripeError => e
      Rails.logger.warn("[MembershipFeeSyncJob] membership #{membership.id}: #{e.message}")
    end
  end
end
