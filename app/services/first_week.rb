# A new account's first week: the getting-started guide on Home, the welcome
# email, and the "your link just got its first click" email — the moment the
# product proves itself, which until now happened silently.
module FirstWeek
  module_function

  def welcome!(user)
    return unless user&.persisted?

    FirstWeekMailer.with(user: user).welcome.deliver_later
  rescue StandardError => e
    Rails.logger.warn("[FirstWeek] welcome email not queued for user #{user&.id}: #{e.class}: #{e.message}")
  end

  # Called for every human click. One indexed UPDATE that matches a row only
  # the very first time, so the email goes out once and the click path stays cheap.
  def first_click!(link, click)
    return false if click.nil? || click.is_bot

    stamped = User.where(id: link.user_id, first_click_at: nil).update_all(first_click_at: click.created_at || Time.current)
    return false unless stamped == 1

    FirstWeekMailer.with(user_id: link.user_id, link_id: link.id, click_id: click.id).first_click.deliver_later
    true
  rescue StandardError => e
    Rails.logger.warn("[FirstWeek] first-click email not queued for link #{link&.id}: #{e.class}: #{e.message}")
    false
  end

  # ── the getting-started guide ───────────────────────────────────────────────

  def guide(user)
    profile = user.profile
    handle = profile&.handle
    steps = [
      step("link", "Make your first short link", "Paste any address on Home — it's ready to share in a second.",
           "Make a link", "/", user.links.exists?),
      step("click", "Get your first click", "Share it in your bio, a post or an email. We'll email you the moment someone clicks.",
           "Open your links", "/links", user.first_click_at.present?),
      step("page", "Put your links on your page", "Your page#{handle ? " (thin.ly/@#{handle})" : ""} gathers everything for your bio.",
           "Edit your page", handle ? "/@#{handle}" : "/settings/profile", profile&.profile_links&.exists? || false),
      step("campaign", "Plan a campaign", "Tell thin.ly the goal and the budget — it drafts the plan, the links and the copy.",
           "Plan a campaign", "/campaigns/new", user.link_campaigns.where(default: false).exists?),
      step("support", "Let fans support you", "Turn on Support and people can buy you a coffee right from your page.",
           "Set up Support", "/earnings", profile&.support_page&.enabled || false)
    ]
    done = steps.count { |item| item[:done] }
    {
      steps: steps,
      done: done,
      total: steps.size,
      next: steps.find { |item| !item[:done] }&.dig(:key),
      hidden: user.getting_started_hidden_at.present? || done == steps.size
    }
  end

  def hide!(user)
    user.update_columns(getting_started_hidden_at: Time.current)
  end

  def step(key, title, text, cta, path, done)
    { key: key, title: title, text: text, cta: cta, path: path, done: done ? true : false }
  end
end
