module SupportPayments
  # What a visitor to thin.ly/@handle may know about a creator's Support:
  # what a unit costs, how the goal is going, and — if the creator shows it —
  # the most recent supporters. Never an email address, never a hidden message,
  # and never anything at all unless the page can actually take a payment.
  class PublicBlock
    RECENT = 10
    PAGE_SIZE = RECENT
    SORTS = %w[newest top].freeze

    def self.for(profile)
      page = SupportPayments.live_page(profile) or return nil

      new(page).as_json
    end

    # Just the card, without the wall: a post opened away from the creator's
    # page (a #tag's) offers Support but shows no supporters (Phase 6).
    def self.card(profile)
      page = SupportPayments.live_page(profile) or return nil

      new(page).card
    end

    # Cards for posts by many creators at once (the following feed), keyed by
    # profile id; nobody taking support is left out. The same queries however
    # many creators there are.
    def self.cards_for(profiles)
      pages = SupportPayments.live_pages(profiles)
      return {} if pages.empty?

      paid = Support.paid.where(support_page_id: pages.values.map(&:id))
      counts = paid.group(:support_page_id).count
      # Paid since each goal was set, as SupportPage#goal_raised_cents adds it up.
      goals = pages.values.select(&:goal?).map(&:id)
      raised = if goals.empty?
        {}
      else
        paid.joins(:support_page).where(support_page_id: goals)
            .where("support_pages.goal_started_at IS NULL OR supports.paid_at >= support_pages.goal_started_at")
            .group(:support_page_id).sum(:amount_cents)
      end
      pages.transform_values do |page|
        new(page, supporters_count: counts.fetch(page.id, 0), raised_cents: raised.fetch(page.id, 0)).card
      end
    end

    # The supporters a visitor may see on the wall, in the order asked for:
    # paid, not hidden by the creator. "top" puts the biggest support first.
    def self.feed(page, sort: "newest")
      scope = page.supports.paid.where(hidden: false)
      # Nobody the creator blocked. Guest supports (no account) always stay:
      # `NOT IN` alone would drop every row whose supporter_user_id is NULL.
      blocked = Block.where(blocker_id: page.profile.user_id).select(:blocked_id)
      scope = scope.where(supporter_user_id: nil).or(scope.where.not(supporter_user_id: blocked))
      sort == "top" ? scope.order(amount_cents: :desc, paid_at: :desc, id: :desc) : scope.newest_first
    end

    # One entry on the wall. A private supporter is "Someone" with no message
    # and no reply, so nothing they wrote — or that was written back to them —
    # reaches the page.
    def self.entry(support)
      shown = {
        key: public_key(support), quantity: support.quantity, paid_at: support.paid_at
      }
      if support.is_private?
        shown.merge(name: "Someone", message: nil, reply: nil, replied_at: nil)
      else
        shown.merge(name: support.display_name, message: support.message,
                    reply: support.reply, replied_at: support.reply.present? ? support.replied_at : nil)
      end
    end

    # A stable handle for an entry that gives nothing away about the row behind
    # it: support ids are sequential across every creator on thin.ly.
    def self.public_key(support)
      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "support-entry:#{support.id}")[0, 16]
    end

    # `supporters_count` and `raised_cents`, when already counted for many
    # pages at once (cards_for).
    def initialize(page, supporters_count: nil, raised_cents: nil)
      @page = page
      @supporters_count = supporters_count
      @raised_cents = raised_cents
    end

    def as_json(*)
      card.merge(
        recent: recent,
        # How many entries the whole wall has, so the page can offer "Show more".
        recent_total: @page.show_supporters? ? self.class.feed(@page).count : 0
      )
    end

    def card
      {
        unit_name: @page.unit_name,
        unit_emoji: @page.unit_emoji,
        unit_price_cents: @page.unit_price_cents,
        currency: @page.currency,
        suggested_quantities: @page.suggested_quantities,
        allow_custom_amount: @page.allow_custom_amount,
        min_amount_cents: Support::MIN_AMOUNT_CENTS,
        max_amount_cents: Support::MAX_AMOUNT_CENTS,
        headline: @page.headline,
        support_message: @page.support_message,
        goal: goal,
        supporters_count: @supporters_count || @page.supports.paid.count
      }
    end

    private

    def goal
      return nil unless @page.goal?

      raised = @raised_cents || @page.goal_raised_cents
      {
        title: @page.goal_title,
        amount_cents: @page.goal_amount_cents,
        raised_cents: raised,
        pct: (raised.to_f / @page.goal_amount_cents).round(3)
      }
    end

    def recent
      return [] unless @page.show_supporters?

      self.class.feed(@page).limit(RECENT).map { |support| self.class.entry(support) }
    end
  end
end
