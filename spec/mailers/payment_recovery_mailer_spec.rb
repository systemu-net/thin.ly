require "rails_helper"

RSpec.describe PaymentRecoveryMailer, type: :mailer do
  let(:user) do
    paying_customer(plan: "creator", interval: "month").tap do |u|
      u.profile.update!(display_name: "Lena")
      u.plan.update!(links: 300)
    end
  end
  let(:subscription) do
    user.thinly_subscription.tap do |s|
      s.update_columns(past_due_since: 1.day.ago, dunning: {
        "amount_cents" => 900, "currency" => "USD", "next_attempt_at" => "2026-12-02T15:00:00Z",
        "invoice_url" => "https://invoice.stripe.com/i/acct_1/test_abc", "notices_sent" => 1
      })
    end
  end

  it "first notice: says nothing has stopped, what is owed, and links straight to the card form" do
    mail = described_class.with(subscription: subscription).first_notice
    body = mail.html_part ? mail.html_part.body.to_s : mail.body.to_s

    expect(mail.subject).to eq("Your thin.ly payment didn't go through — your links still work")
    expect(mail.to).to eq([ user.email ])
    expect(body).to include("Hi Lena,").and include("$9").and include("Nothing has stopped")
    expect(body).to include("/settings/billing?fix=card").and include("December 2")
    expect(body).to include("https://invoice.stripe.com/i/acct_1/test_abc")
  end

  it "last notice: lists what the plan gives, and that links keep working on Free" do
    mail = described_class.with(subscription: subscription).final_notice
    body = mail.body.to_s

    expect(mail.subject).to eq("Last try on December 2: keep your thin.ly Creator plan")
    expect(body).to include("keep working on Free")
    expect(body).to include("the verified badge on your page").and include("300 new links a month (Free has 50)")
    expect(body).to include("a 3% fee on supporter payments (Free pays 5%)")
  end

  it "never puts a non-Stripe link in the email" do
    subscription.update_columns(dunning: subscription.dunning.merge("invoice_url" => "https://evil.example.com/pay"))
    body = described_class.with(subscription: subscription).reminder.body.to_s

    expect(body).not_to include("evil.example.com")
    expect(body).to include("/settings/billing?fix=card")
  end
end
