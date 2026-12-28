require "rails_helper"

# rubocop:disable Metrics/BlockLength
RSpec.describe StripeSplit::Catalog do
  let(:source) { { api_key: "sk_test_levelcode" } }
  let(:target) { { api_key: "sk_test_thinly" } }
  let(:out) { StringIO.new }

  def list(*objects)
    Stripe::ListObject.construct_from(object: "list", data: objects, has_more: false, url: "/v1/x")
  end

  let(:plan_product) do
    Stripe::Product.construct_from(id: "prod_influencer", object: "product", name: "Influencer", active: true,
                                   metadata: { name: "influencer", links: "500", qr_codes: "50" })
  end
  let(:levelcode_product) do
    Stripe::Product.construct_from(id: "prod_orbits", object: "product", name: "Orbits Pro", active: true, metadata: {})
  end
  let(:current_yearly) do
    Stripe::Price.construct_from(id: "price_year_now", object: "price", product: "prod_influencer", active: true,
                                 currency: "usd", unit_amount: 28_800, billing_scheme: "per_unit",
                                 lookup_key: "influencer_year", recurring: { interval: "year", interval_count: 1 }, metadata: {})
  end
  let(:old_yearly) do
    Stripe::Price.construct_from(id: "price_year_old", object: "price", product: "prod_influencer", active: false,
                                 currency: "usd", unit_amount: 29_000, billing_scheme: "per_unit",
                                 lookup_key: nil, recurring: { interval: "year", interval_count: 1 }, metadata: {})
  end

  before do
    ENV["STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    ENV["THINLY_NEXT_STRIPE_SECRET_KEY"] = "sk_test_thinly"
    ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    allow(Stripe::Account).to receive(:retrieve) do |_id, opts|
      Stripe::Account.construct_from(id: opts == target ? "acct_thinly" : "acct_levelcode")
    end
    allow(Stripe::Product).to receive(:list) { |_params, opts| opts == target ? list : list(plan_product, levelcode_product) }
    allow(Stripe::Price).to receive(:list) do |params, opts|
      if opts == target then list
      elsif params[:lookup_keys] then list(Stripe::Price.construct_from(id: "price_orbits", product: "prod_orbits"))
      elsif params[:product] == "prod_influencer" then params[:active] ? list(current_yearly) : list(old_yearly)
      else list
      end
    end
    allow(Stripe::Coupon).to receive(:retrieve).and_return(Stripe::Coupon.construct_from(id: SaveOffers::COUPON_ID))
    allow(Stripe::BillingPortal::Configuration).to receive(:list).and_return(list)
    allow(Stripe::Product).to receive(:create).and_return(Stripe::Product.construct_from(id: "prod_new"))
    allow(Stripe::Price).to receive(:create) { |params, _opts| Stripe::Price.construct_from(id: "new_#{params[:metadata]["copied_from"]}") }
    allow(Stripe::Price).to receive(:update)
    allow(Stripe::BillingPortal::Configuration).to receive(:create).and_return(double(id: "bpc_new"))
  end

  it "copies thin.ly's plan products with their limits, leaving LevelCode's behind" do
    described_class.new(apply: true, out: out).call

    expect(Stripe::Product).to have_received(:create).once
    expect(Stripe::Product).to have_received(:create).with(
      hash_including(name: "Influencer",
                     metadata: hash_including("links" => "500", "qr_codes" => "50", "copied_from" => "prod_influencer")),
      target
    )
  end

  it "copies every price, archived ones too, so nobody is repriced" do
    described_class.new(apply: true, out: out).call

    expect(Stripe::Price).to have_received(:create)
      .with(hash_including(product: "prod_new", unit_amount: 28_800, lookup_key: "influencer_year"), target)
    expect(Stripe::Price).to have_received(:create)
      .with(hash_including(product: "prod_new", unit_amount: 29_000, metadata: hash_including("copied_from" => "price_year_old")), target)
  end

  it "keeps the copy of an archived price active and without a lookup key, so the move can still use it" do
    described_class.new(apply: true, out: out).call

    expect(Stripe::Price).to have_received(:create).with(
      satisfy do |params|
        params[:unit_amount] == 29_000 && !params.key?(:lookup_key) && !params.key?(:active) &&
          params[:metadata][StripeSplit::ARCHIVE_AFTER_MOVE] == "true"
      end,
      target
    )
    expect(Stripe::Price).not_to have_received(:update)
    expect(out.string).to include("its copy stays active until the move is done")
  end

  it "keeps the copy of an archived product active too" do
    allow(plan_product).to receive(:active).and_return(false)

    described_class.new(apply: true, out: out).call

    expect(Stripe::Product).to have_received(:create).with(
      satisfy { |params| !params.key?(:active) && params[:metadata][StripeSplit::ARCHIVE_AFTER_MOVE] == "true" }, target
    )
  end

  it "gives the portal configuration with cancelling turned off" do
    result = described_class.new(apply: true, out: out).call

    expect(result.portal_configuration).to eq("bpc_new")
    expect(Stripe::BillingPortal::Configuration).to have_received(:create)
      .with(hash_including(features: hash_including(subscription_cancel: { enabled: false })), target)
  end

  it "changes nothing in a dry run" do
    result = described_class.new(apply: false, out: out).call

    expect(result.prices).to eq(2)
    expect(Stripe::Product).not_to have_received(:create)
    expect(Stripe::Price).not_to have_received(:create)
    expect(Stripe::BillingPortal::Configuration).not_to have_received(:create)
  end

  it "skips what an earlier run already copied" do
    copied = Stripe::Price.construct_from(id: "price_done", metadata: { "copied_from" => "price_year_now" })
    allow(Stripe::Price).to receive(:list) do |params, opts|
      if opts == target then params[:active] ? list(copied) : list
      elsif params[:lookup_keys] then list
      elsif params[:product] == "prod_influencer" then params[:active] ? list(current_yearly) : list(old_yearly)
      else list
      end
    end

    described_class.new(apply: true, out: out).call

    expect(Stripe::Price).to have_received(:create).once
    expect(Stripe::Price).to have_received(:create).with(hash_including(unit_amount: 29_000), target)
  end

  it "refuses to copy an account onto itself" do
    allow(Stripe::Account).to receive(:retrieve).and_return(Stripe::Account.construct_from(id: "acct_same"))
    expect { described_class.new(apply: true, out: out).call }.to raise_error(StripeSplit::Error, /nothing to move/)
  end

  it "maps old price ids to their active copies, the ones a subscription can be made on" do
    allow(Stripe::Price).to receive(:list).and_return(
      list(Stripe::Price.construct_from(id: "price_new", metadata: { "copied_from" => "price_old" }))
    )
    expect(described_class.price_map(target)).to eq("price_old" => "price_new")
    expect(Stripe::Price).to have_received(:list).once.with(hash_including(active: true), target)
  end

  describe ".archive_after_move" do
    def marked(kind, id) = kind.construct_from(id: id, metadata: { StripeSplit::ARCHIVE_AFTER_MOVE => "true" })

    before do
      allow(Stripe::Subscription).to receive(:list).and_return(list)
      allow(Stripe::Price).to receive(:list)
        .and_return(list(marked(Stripe::Price, "price_copy_old"), Stripe::Price.construct_from(id: "price_copy_now", metadata: {})))
      allow(Stripe::Product).to receive(:list).and_return(list(marked(Stripe::Product, "prod_copy_old")))
      allow(Stripe::Product).to receive(:update)
    end

    it "archives the copies of archived prices and products once everything has moved" do
      expect(described_class.archive_after_move(apply: true, out: out)).to eq(2)

      expect(Stripe::Price).to have_received(:update).with("price_copy_old", { active: false }, target)
      expect(Stripe::Price).not_to have_received(:update).with("price_copy_now", anything, anything)
      expect(Stripe::Product).to have_received(:update).with("prod_copy_old", { active: false }, target)
    end

    it "only lists them in a dry run" do
      expect(described_class.archive_after_move(apply: false, out: out)).to eq(2)
      expect(Stripe::Price).not_to have_received(:update)
      expect(out.string).to include("would archive price price_copy_old")
    end

    it "refuses while a thin.ly subscription is still on today's account" do
      left = Stripe::Subscription.construct_from(
        id: "sub_left", customer: "cus_1", status: "active",
        items: { object: "list", data: [ { price: { lookup_key: "influencer_year" } } ] }
      )
      allow(Stripe::Subscription).to receive(:list).and_return(list(left))

      expect { described_class.archive_after_move(apply: true, out: out) }
        .to raise_error(StripeSplit::Error, /still on today's account/)
      expect(Stripe::Price).not_to have_received(:update)
    end
  end
end
# rubocop:enable Metrics/BlockLength
