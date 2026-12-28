require "rails_helper"

# rubocop:disable Metrics/BlockLength
RSpec.describe StripeSplit::Subscriptions do
  let(:source) { { api_key: "sk_test_levelcode" } }
  let(:target) { { api_key: "sk_test_thinly" } }
  let(:out) { StringIO.new }
  let(:anchor) { 20.days.from_now.to_i }
  let(:user) { create(:user) }
  let!(:row) do
    user.update_columns(stripe_id: "cus_1")
    user.thinly_subscription.tap do |subscription|
      subscription.update!(subscription_id: "sub_old", customer_id: "cus_1", status: "active",
                           stripe_price_id: "price_old", mrr_cents: 750, interval: "year")
    end
  end
  let(:card_map) do
    StripeSplit::CardMap.new([ { "customer_id_old" => "cus_1", "customer_id_new" => "cus_1",
                                 "payment_method_id_old" => "pm_old", "payment_method_id_new" => "pm_new" } ])
  end

  # What each account holds, by id.
  let(:on_source) { { "sub_old" => old_subscription } }
  let(:on_target) { {} }
  let(:open_invoices) { [] }

  def list(*objects)
    Stripe::ListObject.construct_from(object: "list", data: objects, has_more: false, url: "/v1/x")
  end

  def old_subscription(status: "active", lookup_key: "influencer_year", period_end: anchor, interval: "year", item: {}, **extra)
    Stripe::Subscription.construct_from({
      id: "sub_old", object: "subscription", status: status, customer: "cus_1",
      collection_method: "charge_automatically", cancel_at_period_end: false, metadata: {},
      default_payment_method: "pm_old", discounts: [],
      items: { object: "list", data: [ {
        id: "si_old", quantity: 1, current_period_start: 10.days.ago.to_i, current_period_end: period_end,
        price: { id: "price_old", lookup_key: lookup_key, unit_amount: 29_000, recurring: { interval: interval } }
      }.merge(item) ] }
    }.merge(extra))
  end

  def new_subscription(id: "sub_new", **extra)
    Stripe::Subscription.construct_from({
      id: id, object: "subscription", status: "active", customer: "cus_1", cancel_at_period_end: false,
      metadata: { StripeSplit::MIGRATED_FROM => "sub_old" },
      items: { object: "list", data: [ {
        id: "si_new", current_period_start: Time.current.to_i, current_period_end: anchor,
        price: { id: "price_new", recurring: { interval: "year" } }
      } ] }
    }.merge(extra))
  end

  def mover(apply: true)
    described_class.new(card_map: card_map, apply: apply, out: out)
  end

  before do
    ENV["THINLY_BILLING_FROZEN"] = "true"
    ENV["STRIPE_SPLIT"] = "true"
    ENV["STRIPE_SECRET_KEY"] = "sk_test_thinly"
    ENV["STRIPE_WEBHOOK_SIGNING_SECRET"] = "whsec_thinly"
    ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    allow(Stripe::Account).to receive(:retrieve) do |_id, opts|
      Stripe::Account.construct_from(id: opts == target ? "acct_thinly" : "acct_levelcode")
    end
    allow(StripeSplit::Catalog).to receive(:price_map).and_return("price_old" => "price_new")
    allow(Stripe::Subscription).to receive(:retrieve) do |id, opts|
      key = id.is_a?(Hash) ? id[:id] : id
      found = (opts == target ? on_target : on_source)[key]
      found || raise(Stripe::InvalidRequestError.new("No such subscription: '#{key}'", "id", http_status: 404))
    end
    allow(Stripe::Customer).to receive(:retrieve).with("cus_1", target).and_return(Stripe::Customer.construct_from(id: "cus_1"))
    allow(Stripe::Subscription).to receive(:list).and_return(list)
    allow(Stripe::Subscription).to receive(:create).and_return(new_subscription)
    allow(Stripe::Subscription).to receive(:cancel)
    allow(Stripe::Subscription).to receive(:update)
    allow(Stripe::InvoiceItem).to receive(:list).and_return(list)
    allow(Stripe::Invoice).to receive(:list) { list(*open_invoices) }
    # As Stripe leaves them once a cancel has stopped their collection.
    allow(Stripe::Invoice).to receive(:retrieve) { |id, _opts| Stripe::Invoice.construct_from(id: id, status: "open", auto_advance: false) }
    allow(Stripe::Invoice).to receive(:update)
  end

  it "won't move anything before the split, while thin.ly still bills through today's account" do
    ENV.delete("STRIPE_SPLIT")
    expect { mover.call }.to raise_error(StripeSplit::Error, /STRIPE_SPLIT/)
  end

  it "rehearses before the split with thin.ly's next key, changing nothing" do
    ENV.delete("STRIPE_SPLIT")
    ENV.delete("THINLY_BILLING_FROZEN")
    ENV["STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = "sk_test_thinly"

    expect(mover(apply: false).call.map(&:status)).to eq([ :planned ])
    expect(Stripe::Subscription).not_to have_received(:create)
  end

  it "requires a freeze before moving or retiring subscriptions" do
    ENV.delete("THINLY_BILLING_FROZEN")
    expect { mover.call }.to raise_error(StripeSplit::Error, /THINLY_BILLING_FROZEN/)
    expect(Stripe::Subscription).not_to have_received(:create)
    expect(Stripe::Subscription).not_to have_received(:cancel)
  end

  describe "moving a subscription" do
    let(:open_invoices) do
      [ Stripe::Invoice.construct_from(id: "in_levelcode", auto_advance: true, subscription: "sub_levelcode"),
        Stripe::Invoice.construct_from(id: "in_paused", auto_advance: false, subscription: "sub_levelcode") ]
    end

    it "creates the same plan on thin.ly's account: same price by id, same customer and card, charged on the old date" do
      mover.call

      expect(Stripe::Subscription).to have_received(:create).with(
        hash_including(
          customer: "cus_1",
          items: [ { price: "price_new", quantity: 1 } ],
          billing_cycle_anchor: anchor,
          proration_behavior: "none",
          default_payment_method: "pm_new",
          metadata: hash_including(StripeSplit::MIGRATED_FROM => "sub_old")
        ),
        target.merge(idempotency_key: "thinly-move-sub_old")
      )
    end

    it "never looks prices up by lookup key, which would move yearly customers to today's prices" do
      expect(Stripe::Price).not_to receive(:list)
      mover.call
    end

    it "points the plan row at the new subscription without touching the revenue figures" do
      expect { mover.call }.not_to change(AccountEvent, :count)

      row.reload
      expect(row.subscription_id).to eq("sub_new")
      expect(row.stripe_price_id).to eq("price_new")
      expect(row.customer_id).to eq("cus_1")
      expect(row.mrr_cents).to eq(750)
      expect(row.current_period_end.to_i).to eq(anchor)
    end

    it "ends the old one with no refund and no proration, naming the new one" do
      mover.call

      expect(Stripe::Subscription).to have_received(:cancel).with(
        "sub_old",
        { prorate: false, invoice_now: false, cancellation_details: { comment: a_string_including("sub_new") } },
        source
      )
      expect(Stripe::Subscription).not_to have_received(:update)
    end

    it "keeps collecting the customer's other open invoices that were being collected" do
      mover.call
      expect(Stripe::Invoice).to have_received(:update).with("in_levelcode", { auto_advance: true }, source)
      expect(Stripe::Invoice).not_to have_received(:update).with("in_paused", anything, anything)
    end

    it "names those invoices in the cancellation comment, saved with the cancel itself" do
      mover.call
      expect(Stripe::Subscription).to have_received(:cancel).with(
        "sub_old",
        hash_including(cancellation_details: { comment: "Moved to thin.ly's own Stripe account as sub_new. " \
                                                        "#{described_class::RESTORE_NOTE} in_levelcode" }),
        source
      )
    end

    it "only reports what it would do in a dry run" do
      outcomes = mover(apply: false).call

      expect(outcomes.map(&:status)).to eq([ :planned ])
      expect(Stripe::Subscription).not_to have_received(:create)
      expect(Stripe::Subscription).not_to have_received(:cancel)
      expect(row.reload.subscription_id).to eq("sub_old")
    end

    describe "discounts" do
      let(:coupon) do
        { id: SaveOffers::COUPON_ID, object: "coupon", duration: "repeating", duration_in_months: 2, percent_off: 50, name: "Stay" }
      end

      def discounted(ends:, coupon_attributes: coupon, **attributes)
        old_subscription(discounts: [ { id: "di_1", object: "discount", end: ends, source: { coupon: coupon_attributes } } ], **attributes)
      end

      before do
        allow(Stripe::Coupon).to receive(:retrieve)
          .and_raise(Stripe::InvalidRequestError.new("No such coupon", "id", http_status: 404))
        allow(Stripe::Coupon).to receive(:create) { |params, _opts| Stripe::Coupon.construct_from(id: params[:id]) }
      end

      it "carries the rest of a cancel-offer discount, not a fresh one" do
        on_source["sub_old"] = discounted(ends: 25.days.from_now.to_i)

        mover.call

        expect(Stripe::Coupon).to have_received(:create)
          .with(hash_including(id: "#{SaveOffers::COUPON_ID}_1m", duration: "repeating", duration_in_months: 1, percent_off: 50), target)
        expect(Stripe::Subscription).to have_received(:create)
          .with(hash_including(discounts: [ { coupon: "#{SaveOffers::COUPON_ID}_1m" } ]), anything)
      end

      it "covers just the renewals a limited-time discount still has, never one more" do
        # Renews in 25 days and again a month later; the discount ends between the two.
        on_source["sub_old"] = discounted(ends: 35.days.from_now.to_i, interval: "month", period_end: 25.days.from_now.to_i)

        mover.call

        expect(Stripe::Coupon).to have_received(:create)
          .with(hash_including(id: "#{SaveOffers::COUPON_ID}_1m", duration_in_months: 1), target)
      end

      it "follows Stripe's renewal days from the billing anchor, month ends included" do
        travel_to(Time.utc(2027, 2, 10, 12)) do
          # Billed on the 31st: Feb 28, then Mar 31. A discount ending Mar 30 covers Feb 28 only.
          on_source["sub_old"] = discounted(
            ends: Time.utc(2027, 3, 30, 12).to_i, interval: "month",
            period_end: Time.utc(2027, 2, 28, 12).to_i, billing_cycle_anchor: Time.utc(2026, 10, 31, 12).to_i
          )
          mover.call
        end

        expect(Stripe::Coupon).to have_received(:create).with(hash_including(id: "#{SaveOffers::COUPON_ID}_1m"), target)
      end

      it "drops a discount that ends before the next renewal" do
        on_source["sub_old"] = discounted(ends: 10.days.from_now.to_i)
        mover.call
        expect(Stripe::Subscription).to have_received(:create).with(satisfy { |params| !params.key?(:discounts) }, anything)
      end

      it "waits rather than carry a discount no whole number of months reproduces" do
        travel_to(Time.utc(2027, 5, 14, 12)) do
          # Renewed half an hour ago: a coupon counted from now would end too close to a renewal.
          renewed = 30.minutes.ago
          on_source["sub_old"] = discounted(ends: (renewed + 1.month + 10.days).to_i, interval: "month",
                                            period_end: (renewed + 1.month).to_i)
          expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("can't be carried exactly"))
        end
        expect(Stripe::Subscription).not_to have_received(:create)
      end

      it "leaves a one-time discount still to use for after its next invoice" do
        on_source["sub_old"] = discounted(ends: nil, coupon_attributes: coupon.merge(duration: "once"))
        expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("one-time discount"))
        expect(Stripe::Subscription).not_to have_received(:create)
      end

      it "leaves a discount on the plan item for a person" do
        on_source["sub_old"] = old_subscription(item: { discounts: [ "di_item" ] })
        expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("plan item"))
      end
    end

    context "when the customer copy gave the customer a new id" do
      let(:card_map) do
        StripeSplit::CardMap.new([ { "customer_id_old" => "cus_1", "customer_id_new" => "cus_new",
                                     "payment_method_id_old" => "pm_old", "payment_method_id_new" => "pm_new" } ])
      end

      before do
        allow(Stripe::Customer).to receive(:retrieve).with("cus_new", target).and_return(Stripe::Customer.construct_from(id: "cus_new"))
        allow(Stripe::Subscription).to receive(:create).and_return(new_subscription(customer: "cus_new"))
      end

      it "points the person at the new customer, keeping the old one as LevelCode's" do
        mover.call
        expect(user.reload).to have_attributes(stripe_id: "cus_new", levelcode_stripe_id: "cus_1")
        expect(row.reload.customer_id).to eq("cus_new")
      end

      it "writes the plan row and the person together, so a failure between them leaves both for the rerun" do
        allow_any_instance_of(User).to receive(:update_columns).and_raise(ActiveRecord::StatementInvalid, "connection lost")

        expect { mover.call }.to raise_error(ActiveRecord::StatementInvalid)

        expect(row.reload.subscription_id).to eq("sub_old")
        expect(user.reload.stripe_id).to eq("cus_1")
      end
    end

    it "keeps a scheduled cancellation" do
      on_source["sub_old"] = old_subscription(cancel_at_period_end: true)
      mover.call
      expect(Stripe::Subscription).to have_received(:create).with(hash_including(cancel_at_period_end: true), anything)
    end

    it "keeps a trial's end date instead of an anchor" do
      trial_end = 5.days.from_now.to_i
      on_source["sub_old"] = old_subscription(status: "trialing", trial_end: trial_end)
      mover.call
      expect(Stripe::Subscription).to have_received(:create)
        .with(a_hash_including(trial_end: trial_end).and(satisfy { |params| !params.key?(:billing_cycle_anchor) }), anything)
    end

    it "carries pending proration over as balance before the cancel drops it" do
      allow(Stripe::InvoiceItem).to receive(:list)
        .and_return(list(Stripe::InvoiceItem.construct_from(id: "ii_1", amount: -1200, subscription: "sub_old")))
      allow(Stripe::Customer).to receive(:create_balance_transaction)

      mover.call

      expect(Stripe::Customer).to have_received(:create_balance_transaction)
        .with("cus_1", hash_including(amount: -1200), target.merge(idempotency_key: "thinly-move-pending-sub_old"))
    end
  end

  describe "what it leaves for a person" do
    it "skips an overdue subscription" do
      on_source["sub_old"] = old_subscription(status: "past_due")
      expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("settle it"))
    end

    it "skips one renewing within two hours" do
      on_source["sub_old"] = old_subscription(period_end: 1.hour.from_now.to_i)
      expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("run again"))
    end

    it "skips a LevelCode plan" do
      on_source["sub_old"] = old_subscription(lookup_key: "orbits_pro")
      expect(mover.call.first).to have_attributes(status: :skipped, note: "a LevelCode plan")
    end

    it "skips one whose card isn't in the mapping file" do
      on_source["sub_old"] = old_subscription(default_payment_method: "pm_unmapped")
      expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("isn't in the mapping file"))
      expect(Stripe::Subscription).not_to have_received(:create)
    end

    it "skips one whose price wasn't copied" do
      allow(StripeSplit::Catalog).to receive(:price_map).and_return({})
      expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("copy_catalog"))
    end

    it "skips one whose customer isn't in thin.ly's account yet" do
      allow(Stripe::Customer).to receive(:retrieve).with("cus_1", target)
        .and_raise(Stripe::InvalidRequestError.new("No such customer", "id", http_status: 404))
      expect(mover.call.first).to have_attributes(status: :skipped, note: a_string_including("customer copy"))
    end
  end

  describe "running again" do
    it "does not replace the plan or retire the original for a canceled copy" do
      allow(Stripe::Subscription).to receive(:list).and_return(list(new_subscription(status: "canceled")))
      expect { mover.call }.to raise_error(StripeSplit::Error, /Check replacement/)
      expect(row.reload.subscription_id).to eq("sub_old")
      expect(Stripe::Subscription).not_to have_received(:cancel)
    end

    it "refuses to retire an unrelated customer's subscription on a retry" do
      row.update!(subscription_id: "sub_new")
      on_target["sub_new"] = new_subscription(customer: "cus_other")
      expect { mover.call }.to raise_error(StripeSplit::Error, /Check replacement/)
      expect(Stripe::Subscription).not_to have_received(:cancel)
    end

    it "finishes a move that stopped before the old subscription ended" do
      row.update!(subscription_id: "sub_new")
      on_target["sub_new"] = new_subscription

      outcome = mover.call.first

      expect(outcome.status).to eq(:done)
      expect(Stripe::Subscription).not_to have_received(:create)
      expect(Stripe::Subscription).to have_received(:cancel).with("sub_old", anything, source)
    end

    it "does nothing more once the old one has ended" do
      row.update!(subscription_id: "sub_new")
      on_target["sub_new"] = new_subscription
      on_source["sub_old"] = old_subscription(status: "canceled")

      expect(mover.call.first.status).to eq(:done)
      expect(Stripe::Subscription).not_to have_received(:cancel)
      expect(Stripe::Invoice).not_to have_received(:update)
    end

    it "switches collection back on for the invoices a run that stopped after the cancel left off" do
      row.update!(subscription_id: "sub_new")
      on_target["sub_new"] = new_subscription
      on_source["sub_old"] = old_subscription(
        status: "canceled",
        cancellation_details: { comment: "Moved to thin.ly's own Stripe account as sub_new. " \
                                         "#{described_class::RESTORE_NOTE} in_levelcode, in_paid" }
      )
      allow(Stripe::Invoice).to receive(:retrieve).with("in_paid", source)
                                                  .and_return(Stripe::Invoice.construct_from(id: "in_paid", status: "paid", auto_advance: false))

      outcome = mover.call.first

      expect(outcome).to have_attributes(status: :done, note: a_string_including("switched collection back on for 1 open invoice"))
      expect(Stripe::Invoice).to have_received(:update).with("in_levelcode", { auto_advance: true }, source)
      expect(Stripe::Invoice).not_to have_received(:update).with("in_paid", anything, anything)
      expect(Stripe::Subscription).not_to have_received(:cancel)
    end

    it "reuses a copy an earlier run made, rather than making a second" do
      allow(Stripe::Subscription).to receive(:list).and_return(list(new_subscription(id: "sub_earlier")))
      mover.call
      expect(Stripe::Subscription).not_to have_received(:create)
      expect(row.reload.subscription_id).to eq("sub_earlier")
    end
  end
end
# rubocop:enable Metrics/BlockLength
