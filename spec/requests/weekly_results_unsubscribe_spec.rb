require "rails_helper"

RSpec.describe "Weekly results: email, unsubscribe and preferences", type: :request do
  let(:user) { create(:user).tap { |u| u.profile.update!(display_name: "Lena") } }
  let(:token) { WeeklyResults.unsubscribe_token(user) }

  describe "the email" do
    it "carries the numbers, one next step and a one-click unsubscribe" do
      clicks_for(user, count: 7, days: 3)
      mail = WeeklyResultsMailer.with(user: user, report: WeeklyResults.report_for(user)).weekly

      expect(mail.subject).to eq("Your week on thin.ly: 7 clicks")
      expect(mail["List-Unsubscribe"].to_s).to eq("<#{SalesMessages.app_origin}/email/unsubscribe/#{token}>")
      expect(mail["List-Unsubscribe-Post"].to_s).to eq("List-Unsubscribe=One-Click")
      body = mail.body.to_s
      expect(body).to include("Hi Lena,").and include("Clicks this week").and include("One thing to do next")
      expect(body).to include("/email/unsubscribe/#{token}")
    end

    it "shows the change against last week in the subject" do
      report = { clicks: 1_240, change_percent: 18, supporters: 0 }
      mail = WeeklyResultsMailer.new.send(:subject_for, report)
      expect(mail).to eq("Your week on thin.ly: 1,240 clicks (+18%)")
    end
  end

  describe "the unsubscribe link" do
    it "asks before turning anything off, so a mail scanner opening the link changes nothing" do
      get "/email/unsubscribe/#{token}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Stop weekly results?")
      expect(WeeklyResults.subscribed?(user.reload)).to be(true)
    end

    it "turns them off from the button, and back on again" do
      post "/email/unsubscribe/#{token}", params: { confirm: "1" }
      expect(response.body).to include("no more weekly results")
      expect(WeeklyResults.subscribed?(user.reload)).to be(false)

      post "/email/unsubscribe/#{token}", params: { resubscribe: "1" }
      expect(response.body).to include("Weekly results are back on")
      expect(WeeklyResults.subscribed?(user.reload)).to be(true)
    end

    it "answers a mail app's one-click request with a plain 200" do
      post "/email/unsubscribe/#{token}", params: { "List-Unsubscribe" => "One-Click" }
      expect(response).to have_http_status(:ok)
      expect(WeeklyResults.subscribed?(user.reload)).to be(false)
    end

    it "refuses a token that was tampered with" do
      get "/email/unsubscribe/#{token}tampered"
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("This link doesn't work")
    end
  end

  describe "GET/PATCH /api/v1/email_preferences" do
    it "switches weekly results off and on from the app" do
      get "/api/v1/email_preferences", headers: auth_headers(user)
      expect(response.parsed_body).to include("weekly_results" => true)

      patch "/api/v1/email_preferences", params: { weekly_results: false }, headers: auth_headers(user), as: :json
      expect(response.parsed_body).to include("weekly_results" => false)
      expect(WeeklyResults.subscribed?(user.reload)).to be(false)
    end
  end

  it "is scheduled for Monday mornings" do
    schedule = YAML.load_file(Rails.root.join("config/schedule.yml"))
    expect(schedule["weekly_results"]).to include("class" => "WeeklyResultsJob", "cron" => "0 14 * * 1")
  end
end
