# frozen_string_literal: true

module StripeSplit
  # Moves each paid thin.ly subscription from today's account to thin.ly's own,
  # during the cutover (DEPLOY_CHECKLIST.md §J), once STRIPE_SPLIT is on.
  #
  # For each one it:
  # 1. creates the same subscription on thin.ly's account: the same price
  #    (mapped by the old price's id, so nobody is repriced), the same customer
  #    and card (from Stripe's mapping file), the first charge on the old
  #    renewal date with no proration, the same billing mode, and what is left
  #    of a pause, a trial or a scheduled cancellation. A discount is carried
  #    only when the copy gets exactly what is left of it (#carried_discounts);
  #    otherwise the subscription is left for a person;
  # 2. writes the plan row itself (new ids, status, periods), leaving the
  #    revenue figures alone, so nothing reads as churn or new revenue;
  # 3. ends the old subscription with no refund and no proration, naming the
  #    new one in its cancellation comment. The old subscription is never
  #    updated: after the split its events go to LevelCode's handler, which
  #    ignores thin.ly's plans, but nothing should be sent there needlessly.
  #
  # Ending a subscription stops Stripe's automatic collection of every open
  # invoice the customer has, so any other open invoice that was still being
  # collected (a LevelCode one, say) is switched back on afterwards. Those
  # invoices are listed in the cancellation comment, which is saved with the
  # cancellation itself, so a run that stops before switching them back on
  # leaves the list for the next run. Pending proration items, which a cancel
  # without proration drops, are carried over as customer balance.
  #
  # Safe to rerun: a moved row points at thin.ly's account and is only checked
  # for an old subscription still to end; creation uses one idempotency key per
  # old subscription and first looks for a copy already made.
  class Subscriptions
    MOVABLE = %w[active trialing].freeze
    RENEWAL_MARGIN = 2.hours
    # How far ahead a limited-time discount is followed, in months.
    MAX_MONTHS = 240
    # In the old subscription's cancellation comment, before the invoices whose
    # collection the cancel stops.
    RESTORE_NOTE = "Open invoices to keep collecting:"
    # Kept short of what Stripe stores; invoices past it are still switched
    # back on in the same run, and the report says so.
    COMMENT_LIMIT = 500

    Outcome = Struct.new(:row_id, :user_id, :old_id, :new_id, :status, :note, keyword_init: true)

    def initialize(card_map:, apply:, limit: nil, out: $stdout, now: Time.current)
      @cards = card_map
      @apply = apply
      @limit = limit
      @out = out
      @now = now
    end

    # A dry run works before the split too (with THINLY_NEXT_STRIPE_SECRET_KEY),
    # so the cutover can be rehearsed against production first.
    def call
      if @apply && !StripeAccounts.split?
        raise Error, "Turn STRIPE_SPLIT on first: until then thin.ly still bills through today's account."
      end

      StripeSplit.require_freeze! if @apply
      StripeSplit.accounts!
      @prices = Catalog.price_map(target)
      @outcomes = []
      moved = 0
      rows.find_each do |row|
        break if @limit && moved >= @limit

        outcome = move(row)
        @outcomes << outcome
        moved += 1 if outcome.status == :moved
        say_outcome(outcome)
      end
      @outcomes
    end

    private

    def source = StripeSplit.source_opts
    def target = StripeSplit.target_opts

    def rows
      Subscription.where(product: RevenueLedger::PRODUCT).where.not(subscription_id: [ nil, "" ]).includes(:user)
    end

    def move(row)
      if (moved = find_on_target(row.subscription_id))
        old_id = metadata(moved)[MIGRATED_FROM]
        note = old_id ? retire_old!(old_id, moved) : nil
        return outcome(row, moved.id, :done, [ "already on thin.ly's account", note ].compact.join("; "), old_id: old_id)
      end

      old = Stripe::Subscription.retrieve(
        { id: row.subscription_id, expand: %w[discounts default_payment_method] }, source
      )
      if (reason = skip_reason(old))
        return outcome(row, nil, :skipped, reason, old_id: old.id)
      end

      plan = plan_for(old, row)
      return outcome(row, nil, :skipped, plan[:error], old_id: old.id) if plan[:error]

      return outcome(row, nil, :planned, describe(old, plan), old_id: old.id) unless @apply

      created = find_copy(plan[:customer], old.id) || create_copy(plan, old)
      verify_copy!(created, old, plan[:customer], plan[:price])
      pause!(created, old)
      write_row!(row, created, plan)
      retired = retire_old!(old.id, created)
      outcome(row, created.id, :moved, [ describe(old, plan), retired ].compact.join("; "), old_id: old.id)
    rescue Stripe::StripeError => e
      outcome(row, nil, :error, "#{e.class}: #{e.message}", old_id: row.subscription_id)
    end

    def skip_reason(old)
      item = old.items.data.first
      return "status #{old.status}: settle it before the cutover" unless MOVABLE.include?(old.status)
      return "#{old.items.data.size} items; move it by hand" unless old.items.data.size == 1
      return "a LevelCode plan" if Levelcode.plan(item.price.lookup_key.to_s)
      return "has a subscription schedule; move it by hand" if old.try(:schedule).present?
      return "has a pending update; move it after it resolves" if old.try(:pending_update).present?
      if Array(old.try(:default_tax_rates)).any? || Array(item.try(:tax_rates)).any?
        return "has tax rates, which belong to one account; move it by hand"
      end

      renews_at = Time.at(item.current_period_end)
      return "renews at #{renews_at.utc}; run again once it has renewed" if old.status == "active" && renews_at < @now + RENEWAL_MARGIN

      nil
    end

    # Everything the new subscription needs, or { error: why not }.
    def plan_for(old, row)
      item = old.items.data.first
      new_price = @prices[item.price.id]
      unless new_price
        return { error: "price #{item.price.id} has no active copy in thin.ly's account; run thinly:stripe:copy_catalog" }
      end

      customer = @cards.customer(old.customer)
      unless customer_on_target?(customer)
        return { error: "customer #{customer} isn't in thin.ly's account; wait for the customer copy" }
      end

      old_card = card_of(old)
      new_card = @cards.card(old_card)
      if old_card.present? && new_card.blank?
        return { error: "card #{old_card} isn't in the mapping file; check that it's the right file" }
      end

      discounts, why = carried_discounts(old)
      return { error: why } if why

      {
        customer: customer, price: new_price, card: new_card, old_card: old_card,
        discounts: discounts, row_id: row.id
      }
    end

    def create_copy(plan, old)
      item = old.items.data.first
      params = {
        customer: plan[:customer],
        items: [ { price: plan[:price], quantity: item.quantity || 1 } ],
        proration_behavior: "none",
        collection_method: old.collection_method,
        metadata: metadata(old).merge(MIGRATED_FROM => old.id)
      }
      params[:default_payment_method] = plan[:card] if plan[:card]
      params[:days_until_due] = old.days_until_due if old.collection_method == "send_invoice" && old.try(:days_until_due)
      if trialing?(old)
        params[:trial_end] = old.trial_end
      else
        params[:billing_cycle_anchor] = item.current_period_end
      end
      if old.cancel_at_period_end
        params[:cancel_at_period_end] = true
      elsif old.try(:cancel_at)
        params[:cancel_at] = old.cancel_at
      end
      params[:discounts] = plan[:discounts] if plan[:discounts].any?
      billing_mode = old.try(:billing_mode).try(:type)
      params[:billing_mode] = { type: billing_mode } if billing_mode.present?
      params[:automatic_tax] = { enabled: true } if old.try(:automatic_tax).try(:enabled)
      save_default = old.try(:payment_settings).try(:save_default_payment_method)
      params[:payment_settings] = { save_default_payment_method: save_default } if save_default.present?

      Stripe::Subscription.create(params, target.merge(idempotency_key: "thinly-move-#{old.id}"))
    end

    # A pause can't be set when a subscription is created.
    def pause!(created, old)
      pause = old.try(:pause_collection)
      return if pause.blank? || created.try(:pause_collection).present?

      Stripe::Subscription.update(
        created.id, { pause_collection: { behavior: pause.behavior, resumes_at: pause.try(:resumes_at) }.compact }, target
      )
    end

    # The plan row and the person's customer link are written together: a run
    # that fails between them must not leave the row on thin.ly's account and
    # the person on the old customer, which a rerun would never repair.
    def write_row!(row, created, plan)
      item = created.items.data.first
      Subscription.transaction do
        row.update!(
          subscription_id: created.id,
          stripe_price_id: plan[:price],
          customer_id: plan[:customer],
          status: created.status,
          current_period_start: Time.at(item.current_period_start),
          current_period_end: Time.at(item.current_period_end),
          interval: item.price.try(:recurring).try(:interval) || row.interval,
          cancel_at_period_end: created.cancel_at_period_end || false
        )
        user = row.user
        if user && user.stripe_id != plan[:customer]
          # Stripe keeps customer ids in a copy, so this is a rehearsal, or a
          # customer the copy gave a new id. The old one stays theirs at LevelCode.
          changes = { stripe_id: plan[:customer] }
          changes[:levelcode_stripe_id] = user.stripe_id if user.levelcode_stripe_id.blank?
          user.update_columns(changes)
        end
      end
    end

    # Ends the old subscription if it is still running, carrying pending
    # proration items over and keeping the customer's other invoices collecting.
    # Returns a note for the report, or nil.
    def retire_old!(old_id, replacement)
      old = Stripe::Subscription.retrieve(old_id, source)
      return finish_restoring(old) if old.status == "canceled"
      verify_copy!(replacement, old, @cards.customer(old.customer), @prices[old.items.data.first.price.id])
      return "old #{old_id} still running (dry run)" unless @apply

      target_customer = replacement.customer
      new_id = replacement.id
      notes = []
      carried = carry_pending_items!(old, target_customer)
      notes << "carried #{format_cents(carried)} of pending proration over as balance" if carried.nonzero?
      collecting = open_invoices_collecting(old.customer, except: old.id)
      comment, noted = cancel_comment(new_id, collecting)

      Stripe::Subscription.cancel(
        old.id, { prorate: false, invoice_now: false, cancellation_details: { comment: comment } }, source
      )
      restored = restore_collection!(collecting)
      notes << "kept #{restored.size} other open #{"invoice".pluralize(restored.size)} collecting" if restored.any?
      if noted < collecting.size
        notes << "only #{noted} of #{collecting.size} of those invoices fit in the cancellation comment"
      end
      notes.presence&.join("; ")
    end

    # Names the new subscription, then the invoices whose collection the cancel
    # stops, as many as fit. Returns the comment and how many it names.
    def cancel_comment(new_id, invoice_ids)
      comment = "Moved to thin.ly's own Stripe account as #{new_id}."
      listed = []
      invoice_ids.each do |invoice_id|
        break if "#{comment} #{RESTORE_NOTE} #{(listed + [ invoice_id ]).join(", ")}".length > COMMENT_LIMIT

        listed << invoice_id
      end
      [ listed.any? ? "#{comment} #{RESTORE_NOTE} #{listed.join(", ")}" : comment, listed.size ]
    end

    # The old subscription has ended. The run that ended it may have stopped
    # before switching the invoices its comment names back on, so finish that.
    def finish_restoring(old)
      noted = old.try(:cancellation_details).try(:comment).to_s.split(RESTORE_NOTE, 2)[1]
      invoice_ids = noted.to_s.split(",").map(&:strip).reject(&:empty?)
      waiting = awaiting_collection(invoice_ids)
      return nil if waiting.empty?

      count = "#{waiting.size} open #{"invoice".pluralize(waiting.size)}"
      return "#{count} still to switch collection back on for (dry run)" unless @apply

      waiting.each { |invoice_id| Stripe::Invoice.update(invoice_id, { auto_advance: true }, source) }
      "switched collection back on for #{count}"
    end

    # The invoices still open with automatic collection off.
    def awaiting_collection(invoice_ids)
      invoice_ids.select do |invoice_id|
        invoice = Stripe::Invoice.retrieve(invoice_id, source)
        invoice.status == "open" && !invoice.auto_advance
      end
    end

    # Switches automatic collection back on for those; returns them.
    def restore_collection!(invoice_ids)
      awaiting_collection(invoice_ids).each do |invoice_id|
        Stripe::Invoice.update(invoice_id, { auto_advance: true }, source)
      end
    end

    def carry_pending_items!(old, target_customer)
      total = Stripe::InvoiceItem.list({ customer: old.customer, pending: true, limit: 100 }, source)
                                 .auto_paging_each
                                 .select { |item| subscription_of(item) == old.id }
                                 .sum(&:amount)
      return 0 if total.zero?

      Stripe::Customer.create_balance_transaction(
        target_customer,
        { amount: total, currency: "usd", description: "Carried over from your previous plan when billing moved" },
        target.merge(idempotency_key: "thinly-move-pending-#{old.id}")
      )
      total
    end

    def open_invoices_collecting(customer, except:)
      Stripe::Invoice.list({ customer: customer, status: "open", limit: 100 }, source).auto_paging_each.filter_map do |invoice|
        next if invoice_subscription(invoice) == except

        invoice.id if invoice.auto_advance
      end
    end

    # The discounts for the copy, as [discounts, nil], or [nil, why] when the
    # copy can't get exactly what is left of one: the customer keeps what they
    # were promised, no less and no more, or a person decides.
    def carried_discounts(old)
      if Array(old.items.data.first.try(:discounts)).any?
        return [ nil, "has a discount on its plan item; move it by hand" ]
      end

      carried = []
      Array(old.try(:discounts)).each do |discount|
        coupon = discount.is_a?(String) ? nil : coupon_of(discount)
        return [ nil, "has a discount it can't read; move it by hand" ] unless coupon

        case coupon.duration
        when "forever"
          carried << { coupon: ensure_coupon(coupon, coupon.id) }
        when "repeating"
          months, why = months_to_carry(old, discount)
          return [ nil, why ] if why

          carried << { coupon: ensure_coupon(coupon, "#{coupon.id}_#{months}m", months) } if months.positive?
        else
          # A one-time discount waits for the next invoice, and a new
          # subscription can spend it on a $0 invoice of its own first.
          return [ nil, "has a one-time discount still to use; move it after its next invoice" ]
        end
      end
      [ carried, nil ]
    end

    def coupon_of(discount)
      coupon = discount.try(:source).try(:coupon) || discount.try(:coupon)
      coupon.is_a?(String) ? Stripe::Coupon.retrieve(coupon, source) : coupon
    end

    # Stripe takes a limited-time discount off each renewal invoice made before
    # the discount ends, so what is left of it is the renewals it still covers.
    # The copy's coupon runs from now for just enough whole months to cover the
    # same renewals and end before the next one, with RENEWAL_MARGIN to spare
    # on both sides. Returns [months, nil] (0: nothing left to carry), or
    # [nil, why] when no whole number of months does that, or the renewal dates
    # can't be worked out.
    def months_to_carry(old, discount)
      ends = discount.try(:end)
      return [ nil, "can't tell when its discount ends; move it by hand" ] unless ends

      ends_at = Time.at(ends).utc
      renewals = renewals_through(old, ends_at)
      return [ nil, "can't work out its renewal dates to carry its discount; move it by hand" ] unless renewals

      covered = renewals.count { |at| at < ends_at }
      return [ 0, nil ] if covered.zero?

      last_covered = renewals[covered - 1]
      first_uncovered = renewals[covered]
      start = @now.utc
      months = (1..MAX_MONTHS).find { |count| start.advance(months: count) > last_covered + RENEWAL_MARGIN }
      return [ months, nil ] if months && start.advance(months: months) <= first_uncovered - RENEWAL_MARGIN

      [ nil, "its discount can't be carried exactly right now; run again in a few hours, or move it by hand" ]
    end

    # The old subscription's renewal dates from the next one on, through the
    # first at or after `through`, the way Stripe schedules them: whole months
    # from the billing anchor, on the anchor's day or the month's last day. nil
    # for a price not billed in months or years, or when the dates don't line
    # up with Stripe's own next renewal.
    def renewals_through(old, through)
      item = old.items.data.first
      recurring = item.price.try(:recurring)
      step = { "month" => 1, "year" => 12 }[recurring.try(:interval)]
      return nil unless step

      step *= recurring.try(:interval_count) || 1
      first = Time.at(trialing?(old) ? old.trial_end : item.current_period_end).utc
      anchor = Time.at(old.try(:billing_cycle_anchor) || first.to_i).utc
      offset = ((first.year * 12) + first.month) - ((anchor.year * 12) + anchor.month)
      return nil unless offset >= 0 && (anchor.advance(months: offset) - first).abs < 60

      dates = [ first ]
      dates << anchor.advance(months: offset + (dates.size * step)) while dates.last < through && dates.size < MAX_MONTHS
      dates.last >= through ? dates : nil
    end

    # The same coupon on thin.ly's account, made if missing. A repeating one is
    # remade for just the months that are left.
    def ensure_coupon(coupon, id, months = nil)
      Stripe::Coupon.retrieve(id, target)
      id
    rescue Stripe::InvalidRequestError
      return id unless @apply

      params = { id: id, name: coupon.name, duration: months ? "repeating" : coupon.duration }
      params[:duration_in_months] = months if months
      if coupon.percent_off
        params[:percent_off] = coupon.percent_off
      else
        params[:amount_off] = coupon.amount_off
        params[:currency] = coupon.currency
      end
      Stripe::Coupon.create(params.compact, target).id
    end

    # A retry can find an earlier copy even if it failed to activate or was
    # canceled manually. Never retire the working subscription in that case.
    def verify_copy!(copy, old, customer, price)
      return if MOVABLE.include?(copy.status) && metadata(copy)[MIGRATED_FROM] == old.id &&
                copy.customer == customer && price.present? && copy.items.data.one? &&
                copy.items.data.first.price.id == price && old.items.data.one? &&
                !Levelcode.plan(old.items.data.first.price.lookup_key.to_s)

      raise Error, "Check replacement #{copy.id} for #{old.id} before retiring the original."
    end

    def find_on_target(subscription_id)
      Stripe::Subscription.retrieve(subscription_id, target)
    rescue Stripe::InvalidRequestError => e
      raise unless e.http_status == 404 || e.code == "resource_missing"

      nil
    end

    # A copy made by an earlier run whose idempotency key has since expired.
    def find_copy(customer, old_id)
      Stripe::Subscription.list({ customer: customer, status: "all", limit: 100 }, target).auto_paging_each.find do |subscription|
        metadata(subscription)[MIGRATED_FROM] == old_id
      end
    end

    def customer_on_target?(customer)
      !Stripe::Customer.retrieve(customer, target).try(:deleted)
    rescue Stripe::InvalidRequestError
      false
    end

    # The card the old subscription charges: its own, or the customer's default.
    def card_of(old)
      own = id_of(old.try(:default_payment_method)) || id_of(old.try(:default_source))
      return own if own

      customer = Stripe::Customer.retrieve(old.customer, source)
      id_of(customer.try(:invoice_settings).try(:default_payment_method)) || id_of(customer.try(:default_source))
    end

    def trialing?(old)
      old.status == "trialing" && old.try(:trial_end).to_i > @now.to_i
    end

    def subscription_of(item)
      item.try(:subscription) || item.try(:parent).try(:subscription_details).try(:subscription)
    end

    def invoice_subscription(invoice)
      invoice.try(:parent).try(:subscription_details).try(:subscription) || invoice.try(:subscription)
    end

    def metadata(object)
      object.metadata.to_h.transform_keys(&:to_s)
    end

    def id_of(value)
      value.is_a?(String) ? value.presence : value.try(:id)
    end

    def describe(old, plan)
      item = old.items.data.first
      price = item.price
      amount = price.unit_amount ? format_cents(price.unit_amount) : "?"
      first_charge = trialing?(old) ? Time.at(old.trial_end) : Time.at(item.current_period_end)
      parts = [ "#{price.lookup_key || price.id} #{amount}/#{price.try(:recurring).try(:interval)}",
                "next charge #{first_charge.utc.to_date}",
                plan[:card] ? "card #{plan[:old_card]} → #{plan[:card]}" : "no card on file" ]
      parts << "#{plan[:discounts].size} discount carried" if plan[:discounts].any?
      parts << "cancels at period end" if old.cancel_at_period_end
      parts << "paused" if old.try(:pause_collection).present?
      parts.join(", ")
    end

    def format_cents(cents)
      format("$%.2f", cents / 100.0)
    end

    def outcome(row, new_id, status, note, old_id:)
      Outcome.new(row_id: row.id, user_id: row.user_id, old_id: old_id, new_id: new_id, status: status, note: note)
    end

    def say_outcome(outcome)
      @out.puts(
        "  #{outcome.status.to_s.ljust(7)} row #{outcome.row_id} · user #{outcome.user_id} · " \
        "#{outcome.old_id} → #{outcome.new_id || "—"} · #{outcome.note}"
      )
    end
  end
end
