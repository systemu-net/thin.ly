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

    # true when nothing needs a person.
    def call
      left = still_on_old_account
      revenue = AccountEvent.where(name: AccountEvent::MRR_KINDS).where("created_at >= ?", @since)
      emails = queued_billing_emails

      @out.puts "thin.ly subscriptions still on today's account: #{left.size}"
      left.each { |sub| @out.puts "  #{sub.id} · #{sub.customer} · #{sub.status}" }
      @out.puts "Revenue lines since #{@since.utc}: #{revenue.count}"
      revenue.limit(20).each { |line| @out.puts "  #{line.name} · user #{line.user_id} · #{line.mrr_delta_cents}" }
      @out.puts "Billing emails waiting in the queue: #{emails.size}"
      emails.each { |job| @out.puts "  #{job[:mailer]} · #{job[:enqueued_at]}" }
      left.empty? && revenue.none? && emails.empty?
    end

    private

    def still_on_old_account
      levelcode_keys = Levelcode::PLANS.map { |plan| plan[:stripe_lookup_key] || plan[:key] }
      Stripe::Subscription.list({ status: "all", limit: 100 }, StripeSplit.source_opts).auto_paging_each.select do |sub|
        next false unless LIVE.include?(sub.status)

        key = sub.items.data.first&.price&.lookup_key.to_s
        !levelcode_keys.include?(key)
      end
    end

    def queued_billing_emails
      require "sidekiq/api"
      Sidekiq::Queue.new("mailers").filter_map do |job|
        mailer = Array(job.args).first
        mailer = mailer["arguments"]&.first if mailer.is_a?(Hash)
        next unless mailer.is_a?(String) && BILLING_MAILERS.include?(mailer)

        enqueued = Time.at(job.enqueued_at.to_f)
        { mailer: mailer, enqueued_at: enqueued } if enqueued >= @since
      end
    rescue StandardError => e
      @out.puts "  (could not read the queue: #{e.class}: #{e.message})"
      []
    end
  end
end
