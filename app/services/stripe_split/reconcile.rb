# frozen_string_literal: true

module StripeSplit
  # After the move: is anything of thin.ly's still billing through today's
  # account, and did the cutover write revenue lines or queue billing emails it
  # shouldn't have? Sidekiq is stopped during the cutover, so queued emails are
  # still waiting and can be removed before it starts again.
  class Reconcile
    BILLING_MAILERS = %w[SubscriptionMailer PaymentRecoveryMailer ReferralMailer].freeze
    LIVE = %w[active trialing past_due unpaid].freeze

    def initialize(since:, out: $stdout)
      @since = since
      @out = out
    end

    # true when nothing needs a person. Queues it can't read count as needing one.
    def call
      left = still_on_old_account
      revenue = AccountEvent.where(name: AccountEvent::MRR_KINDS).where("created_at >= ?", @since)
      emails = queued_billing_emails

      @out.puts "thin.ly subscriptions still on today's account: #{left.size}"
      left.each { |sub| @out.puts "  #{sub.id} · #{sub.customer} · #{sub.status}" }
      @out.puts "Revenue lines since #{@since.utc}: #{revenue.count}"
      revenue.limit(20).each { |line| @out.puts "  #{line.name} · user #{line.user_id} · #{line.mrr_delta_cents}" }
      if emails
        @out.puts "Billing emails waiting in the queue: #{emails.size}"
        emails.each { |job| @out.puts "  #{job[:mailer]} · #{job[:queue]} · #{job[:enqueued_at]}" }
      else
        @out.puts "Billing emails waiting in the queue: unknown. Check Sidekiq's " \
                  "#{mail_queues.join(" and ")} #{"queue".pluralize(mail_queues.size)} by hand before starting it."
      end
      left.empty? && revenue.none? && !emails.nil? && emails.empty?
    end

    def still_on_old_account
      levelcode_keys = Levelcode::PLANS.map { |plan| plan[:stripe_lookup_key] || plan[:key] }
      Stripe::Subscription.list({ status: "all", limit: 100 }, StripeSplit.source_opts).auto_paging_each.select do |sub|
        next false unless LIVE.include?(sub.status)

        key = sub.items.data.first&.price&.lookup_key.to_s
        !levelcode_keys.include?(key)
      end
    end

    private

    # Billing emails queued since the cutover began, from every queue Action
    # Mailer puts them on. nil when Sidekiq can't be read: a failure must never
    # pass for an empty queue.
    def queued_billing_emails
      require "sidekiq/api"
      mail_queues.flat_map do |queue|
        Sidekiq::Queue.new(queue).filter_map { |job| billing_email(job, queue) }
      end
    rescue StandardError => e
      @out.puts "  (could not read Sidekiq's queues: #{e.class}: #{e.message})"
      nil
    end

    # The queues each billing mailer's jobs go to, resolved the way Action
    # Mailer resolves them: the mailer's deliver_later_queue_name, or else
    # Active Job's default queue (Rails 7.2 has no separate "mailers" queue by
    # default). "mailers" is read as well, in case a mailer names it.
    def mail_queues
      @mail_queues ||= BILLING_MAILERS.map do |name|
        name.constantize.delivery_job.new(name, "", "deliver_now").queue_name
      end.push("mailers").uniq
    end

    def billing_email(job, queue)
      mailer = Array(job.args).first
      mailer = mailer["arguments"]&.first if mailer.is_a?(Hash)
      return unless mailer.is_a?(String) && BILLING_MAILERS.include?(mailer)

      enqueued = Time.at(job.enqueued_at.to_f)
      { mailer: mailer, queue: queue, enqueued_at: enqueued } if enqueued >= @since
    end
  end
end
