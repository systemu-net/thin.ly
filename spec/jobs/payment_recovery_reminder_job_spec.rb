require "rails_helper"

RSpec.describe PaymentRecoveryReminderJob do
  it "sends whatever failed-payment reminders are due" do
    allow(PaymentRecovery).to receive(:send_due_reminders!).and_return([ [ 1, :reminder ] ])
    described_class.new.perform
    expect(PaymentRecovery).to have_received(:send_due_reminders!)
  end

  it "is scheduled daily" do
    schedule = YAML.load_file(Rails.root.join("config/schedule.yml"))
    expect(schedule).to include("payment_recovery_reminders" => include("class" => "PaymentRecoveryReminderJob", "cron" => "0 15 * * *"))
  end
end
