# Small, batched reads about what accounts are doing, shared by the save list
# (AccountHealth) and the hot-lead list (LeadSignals). Each method is one or two
# grouped queries for a whole set of accounts, never one query per account.
module AccountSignals
  module_function

  # Human clicks on each owner's links: { user_id => [last 14 days, the 14 before] }.
  def click_windows(user_ids, now:)
    return {} if user_ids.empty?

    split = now - 14.days
    scope = Click.joins(:link).where(links: { user_id: user_ids }, is_bot: [ false, nil ])
    recent = scope.where(created_at: split..now).group("links.user_id").count
    previous = scope.where(created_at: (now - 28.days)...split).group("links.user_id").count
    (recent.keys | previous.keys).index_with { |id| [ recent[id].to_i, previous[id].to_i ] }
  end

  # When each account last did something we can see: signed in, or made a link.
  # Sign-ins were only recorded from this release on, so the newest link stands
  # in for older accounts until they come back.
  def last_activity(users)
    newest_link = Link.where(user_id: users.map(&:id)).group(:user_id).maximum(:created_at)
    users.to_h { |user| [ user.id, [ user.last_seen_at, newest_link[user.id] ].compact.max ] }
  end

  def link_counts(user_ids)
    return {} if user_ids.empty?

    Link.where(user_id: user_ids).group(:user_id).count
  end

  def days_since(time, now:)
    return nil unless time

    ((now - time) / 1.day).floor
  end
end
