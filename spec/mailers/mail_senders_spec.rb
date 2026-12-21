require "rails_helper"

# Each product's emails come from its own sender, with its own reply address
# and mail login, and link to its own site.
# rubocop:disable Metrics/BlockLength
RSpec.describe "Mail senders" do
  let(:user) { create(:user) }

  def smtp_login_env(user_name: "postmaster@levelcode.ai", password: "secret")
    ENV["LEVELCODE_SMTP_USER_NAME"] = user_name
    ENV["LEVELCODE_SMTP_PASSWORD"] = password
  end

  after do
    %w[LEVELCODE_SMTP_USER_NAME LEVELCODE_SMTP_PASSWORD LEVELCODE_MAIL_FROM].each { |name| ENV.delete(name) }
  end

  describe "thin.ly" do
    it "sends under its own name, with replies going to support" do
      mail = FirstWeekMailer.with(user: user).welcome

      expect(mail[:from].display_names).to eq([ "thin.ly" ])
      expect(mail.from).to eq([ "notifications@thin.ly" ])
      expect(mail.reply_to).to eq([ "support@thin.ly" ])
    end

    it "no longer calls itself a URL shortener in the footer" do
      expect(FirstWeekMailer.with(user: user).welcome.body.encoded).not_to include("Smart URL Shortener")
    end
  end

  describe "LevelCode" do
    it "keeps today's sender until its own mail login is set, so sign-in codes keep arriving" do
      mail = LevelcodeAuthMailer.login_code("dev@example.com", "123456")

      expect(mail.from).to eq([ "notifications@thin.ly" ])
      expect(mail[:from].display_names).to eq([ "LevelCode" ])
      expect(mail.reply_to).to be_blank
    end

    it "sends from levelcode.ai once its own login is set, with LevelCode's reply address" do
      smtp_login_env
      mail = LevelcodeAuthMailer.login_code("dev@example.com", "123456")

      expect(mail.from).to eq([ "notifications@levelcode.ai" ])
      expect(mail.reply_to).to eq([ "support@levelcode.ai" ])
    end

    it "uses LevelCode's own Mailgun login, never thin.ly's" do
      smtp_login_env
      expect(Levelcode::MailSender.smtp_settings).to include(
        address: "smtp.mailgun.org", domain: "levelcode.ai", user_name: "postmaster@levelcode.ai"
      )
    end

    it "follows LEVELCODE_MAIL_FROM when it is set" do
      ENV["LEVELCODE_MAIL_FROM"] = "LevelCode <hello@levelcode.ai>"
      expect(LevelcodeAuthMailer.login_code("dev@example.com", "123456").from).to eq([ "hello@levelcode.ai" ])
    end

    it "links to LevelCode's own site, which follows LEVELCODE_ORIGIN" do
      allow(Levelcode::Hosts).to receive(:current)
        .and_return(Levelcode::Hosts.new(hosts: "levelcode.example", origin: "https://levelcode.example"))
      mail = LevelcodeBillingMailer.with(user: user, plan: Levelcode.plan("orbits_pro"), plan_key: "orbits_pro",
                                         period_end: 1.month.from_now).welcome

      expect(mail.body.encoded).to include("https://levelcode.example/ai/account")
      expect(mail.body.encoded).not_to include("thin.ly")
    end

    it "sends a LevelCode signup's notice through LevelCode's login" do
      smtp_login_env
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("NOTIFICATION_EMAIL").and_return("ops@example.com")
      levelcode_user = create(:user, signup_product: "levelcode")

      mail = UserMailer.created(levelcode_user)

      expect(mail.from).to eq([ "notifications@levelcode.ai" ])
      expect(mail.delivery_method.settings).to include(user_name: "postmaster@levelcode.ai")
    end
  end

  describe "the first-click email" do
    let(:link) { create(:link, user: user) }

    def first_click(device)
      click = Click.create!(link: link, device_type: device)
      FirstWeekMailer.with(user_id: user.id, link_id: link.id, click_id: click.id).first_click.body.encoded
    end

    it "names the device in words" do
      expect(first_click("desktop")).to include("on a computer")
      expect(first_click("mobile")).to include("on a phone")
    end

    it "says nothing about a device it couldn't tell" do
      expect(first_click("unknown")).not_to include("on a unknown")
      expect(first_click("unknown")).not_to match(/ on a /)
    end
  end
end
# rubocop:enable Metrics/BlockLength
