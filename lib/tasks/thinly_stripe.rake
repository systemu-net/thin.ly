# Moving thin.ly's billing to its own Stripe account (DEPLOY_CHECKLIST.md §J).
# LevelCode keeps today's account. Every step is a dry run unless APPLY=1, and
# safe to run again.
#
#   bin/rails thinly:stripe:check                 # which account each key reaches
#   bin/rails thinly:stripe:preflight             # read-only target checks after setup
#   bin/rails thinly:stripe:copy_catalog          # products, prices, coupon, portal → thin.ly's account
#   bin/rails thinly:stripe:create_endpoints      # thin.ly's two webhook endpoints there
#   bin/rails thinly:stripe:split_customers       # keep today's customers as LevelCode's (before the split)
#   bin/rails thinly:stripe:close_checkouts       # expire thin.ly's open checkouts (frozen, before the split)
#   CARD_MAP=… bin/rails thinly:stripe:move_balances
#   CARD_MAP=… LIMIT=10 bin/rails thinly:stripe:move_subscriptions
#   SINCE="2026-12-01 03:00 UTC" bin/rails thinly:stripe:reconcile
#   bin/rails thinly:stripe:archive_old_prices    # once everything has moved
#   OUT=tmp/rehearsal_map.csv APPLY=1 bin/rails thinly:stripe:rehearsal_copy   # test mode only
namespace :thinly do
  namespace :stripe do
    apply = -> { StripeSplit.apply? }
    dry_run_note = -> { puts "(dry run — set APPLY=1 to make these changes)" unless apply.call }

    desc "Show which Stripe account thin.ly's and LevelCode's keys reach"
    task check: :environment do
      exit(1) unless StripeSplit::Setup.check
    end

    desc "Verify accounts, thin.ly prices, portal and webhook configuration without writing"
    task preflight: :environment do
      exit(1) unless StripeSplit::Setup.check(preflight: true)
    end

    desc "Copy thin.ly's products, prices, cancel-offer coupon and portal settings to its own account"
    task copy_catalog: :environment do
      result = StripeSplit::Catalog.new(apply: apply.call).call
      puts "#{result.products} #{"product".pluralize(result.products)}, #{result.prices} #{"price".pluralize(result.prices)}, " \
           "#{result.skipped.size} skipped"
      puts "STRIPE_PORTAL_CONFIGURATION=#{result.portal_configuration}" if result.portal_configuration
      dry_run_note.call
    end

    desc "Create thin.ly's plan and Connect webhook endpoints on its own account"
    task create_endpoints: :environment do
      StripeSplit::Setup.create_endpoints(apply: apply.call)
      dry_run_note.call
    end

    desc "Keep each person's current Stripe customer as their LevelCode customer (before the split)"
    task split_customers: :environment do
      StripeSplit::Setup.keep_levelcode_customers(apply: apply.call)
      dry_run_note.call
    end

    desc "Cutover, billing frozen, before the split: expire thin.ly's open checkouts and check every completed one arrived"
    task close_checkouts: :environment do
      closed = StripeSplit::Checkouts.close(apply: apply.call)
      dry_run_note.call
      exit(1) unless closed
    end

    desc "Move thin.ly customers' balances (referral credits) to its own account"
    task move_balances: :environment do
      outcomes = StripeSplit::Balances.new(card_map: StripeSplit::CardMap.load(ENV["CARD_MAP"]), apply: apply.call).call
      puts outcomes.group_by(&:status).map { |status, list| "#{list.size} #{status}" }.join(", ").presence || "No balances to move."
      dry_run_note.call
      exit(1) if outcomes.any? { |result| %i[error skipped].include?(result.status) }
    end

    desc "Move thin.ly's subscriptions to its own account (after the split; LIMIT=n per run)"
    task move_subscriptions: :environment do
      limit = ENV["LIMIT"]
      abort "Set LIMIT to a positive integer or omit it." if limit && !limit.match?(/\A[1-9]\d*\z/)
      outcomes = StripeSplit::Subscriptions.new(
        card_map: StripeSplit::CardMap.load(ENV["CARD_MAP"]), apply: apply.call, limit: limit&.to_i
      ).call
      puts outcomes.group_by(&:status).map { |status, list| "#{list.size} #{status}" }.join(", ").presence || "Nothing to move."
      dry_run_note.call
      exit(1) if outcomes.any? { |result| %i[error skipped].include?(result.status) }
    end

    desc "Check nothing of thin.ly's still bills through today's account (SINCE = when the cutover began)"
    task reconcile: :environment do
      since = Time.zone.parse(ENV.fetch("SINCE") { abort "Set SINCE to when the cutover began." })
      exit(1) unless StripeSplit::Reconcile.new(since: since).call
    end

    desc "Once everything has moved: archive the copies of prices and products archived in today's account"
    task archive_old_prices: :environment do
      count = StripeSplit::Catalog.archive_after_move(apply: apply.call)
      puts "#{count} #{"copy".pluralize(count)} #{apply.call ? "archived" : "to archive"}"
      dry_run_note.call
    end

    desc "Test mode only: stand in for Stripe's customer copy and write a mapping file (OUT=path)"
    task rehearsal_copy: :environment do
      abort "Set APPLY=1 to create test customers and write a mapping file." unless apply.call
      StripeSplit::Rehearsal.copy_customers(path: ENV.fetch("OUT", Rails.root.join("tmp/rehearsal_card_map.csv").to_s))
    end
  end
end
