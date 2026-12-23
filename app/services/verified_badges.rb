# Profile#verified_badge? for many pages in batches (the following feed
# shows posts from up to ten creators a page). Same answer as one at a time:
# verified by thin.ly, an active subscription, or a first plan that isn't Free.
module VerifiedBadges
  module_function

  def preload(profiles)
    profiles = Array(profiles).compact
    return profiles if profiles.empty?

    organizations = profiles.select { |profile| ProtectedBrand.canonical(profile.handle)&.claimable? }
    if organizations.any?
      ActiveRecord::Associations::Preloader.new(records: organizations, associations: :approved_brand_claim).call
    end

    subscriptions = Subscription.where(user_id: profiles.map(&:user_id).uniq).pluck(:id, :user_id, :status)
    active = subscriptions.filter_map { |_id, user_id, status| user_id if status == "active" }.to_set
    owner_of = subscriptions.to_h { |id, user_id, _status| [ id, user_id ] }
    first_plan = {}
    Plan.where(subscription_id: owner_of.keys).order(:id).pluck(:subscription_id, :name).each do |subscription_id, name|
      first_plan[owner_of[subscription_id]] ||= name
    end

    profiles.each do |profile|
      plan = first_plan[profile.user_id].to_s.downcase
      profile.verified_badge = profile.verified? || active.include?(profile.user_id) || (plan.present? && plan != "free")
    end
  end
end
