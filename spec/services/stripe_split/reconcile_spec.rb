require "rails_helper"
require "sidekiq/api"

RSpec.describe StripeSplit::Reconcile do
  let(:out) { StringIO.new }
  let(:since) { 1.hour.ago }
  let(:queues) { {} }

  def list(*objects)
    Stripe::ListObject.construct_from(object: "list", data: objects, has_more: false, url: "/v1/x")
  end

  # A deliver_later job as Sidekiq holds it: Active Job's wrapper around the mail delivery.
  def mail_job(mailer, enqueued_at: Time.current)
    double("Sidekiq::JobRecord", enqueued_at: enqueued_at, args: [ {
      "job_class" => "ActionMailer::MailDeliveryJob", "arguments" => [ mailer, "payment_successful", "deliver_now", {} ]
    } ])
  end

  def reconcile = described_class.new(since: since, out: out).call

  before do
    ENV["LEVELCODE_STRIPE_SECRET_KEY"] = "sk_test_levelcode"
    allow(Stripe::Subscription).to receive(:list).and_return(list)
    allow(Sidekiq::Queue).to receive(:new) { |name| queues.fetch(name, []) }
  end

  it "passes when nothing is left on today's account and no billing email is waiting" do
    expect(reconcile).to be(true)
    expect(out.string).to include("Billing emails waiting in the queue: 0")
  end

  it "reads the queue Action Mailer puts billing emails on, the default one" do
    queues["default"] = [ mail_job("SubscriptionMailer"), mail_job("SubscriptionMailer", enqueued_at: 2.hours.ago) ]

    expect(reconcile).to be(false)
    expect(out.string).to include("Billing emails waiting in the queue: 1", "SubscriptionMailer · default")
  end

  it "still reads the mailers queue, in case a mailer names it" do
    queues["mailers"] = [ mail_job("PaymentRecoveryMailer") ]
    expect(reconcile).to be(false)
  end

  it "fails rather than pass when Sidekiq's queues can't be read" do
    allow(Sidekiq::Queue).to receive(:new).and_raise(Errno::ECONNREFUSED)

    expect(reconcile).to be(false)
    expect(out.string).to include("could not read Sidekiq's queues", "unknown", "by hand")
  end

  it "lists a thin.ly subscription still on today's account" do
    left = Stripe::Subscription.construct_from(
      id: "sub_left", customer: "cus_1", status: "active",
      items: { object: "list", data: [ { price: { lookup_key: "influencer_year" } } ] }
    )
    allow(Stripe::Subscription).to receive(:list).and_return(list(left))

    expect(reconcile).to be(false)
    expect(out.string).to include("thin.ly subscriptions still on today's account: 1", "sub_left")
  end
end
