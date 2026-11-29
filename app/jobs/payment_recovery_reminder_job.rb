# Daily: the failed-payment reminders that are due — the day-3 reminder and the
# day-7 last notice — for thin.ly subscriptions still failing. A subscription
# that was fixed in the meantime is no longer past due and gets nothing.
class PaymentRecoveryReminderJob
  include Sidekiq::Job

  sidekiq_options queue: :mailers, retry: 2

  def perform
    sent = PaymentRecovery.send_due_reminders!
    Rails.logger.info("[PaymentRecovery] reminders sent: #{sent.size}") if sent.any?
  end
end
