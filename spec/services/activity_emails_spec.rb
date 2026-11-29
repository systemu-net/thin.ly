require "rails_helper"

# The email about comments and replies (CREATOR_PAGES.md §3, phase 4): at most
# one an hour, the first five minutes after a comment so a burst arrives as
# one, nothing already read in the bell, switched off in one click.
RSpec.describe ActivityEmails do
  include ActiveSupport::Testing::TimeHelpers

  let(:maria) { make_poster(create(:user), handle: "maria").tap { |page| page.update!(display_name: "Maria") } }
  let(:creator) { maria.user }
  let(:post_record) { publish_post(maria, caption: "Night walk") }

  def comment_by(name, body)
    user = create(:user, onboarding: "fan").tap { |fan| fan.profile.update!(display_name: name) }
    PostComments.create!(post_record, user: user, body: body)
  end

  around { |example| Sidekiq::Testing.fake! { example.run } }
  before { ActionMailer::Base.deliveries.clear }

  it "queues one email five minutes after the first comment, however many follow" do
    freeze_time do
      comment_by("Anna", "Love this")
      comment_by("Ben", "Where is this?")

      expect(ActivityEmailJob.jobs.size).to eq(1)
      expect(ActivityEmailJob.jobs.first["at"]).to be_within(1).of(5.minutes.from_now.to_f)
      expect(creator.reload.activity_email_due_at).to eq(5.minutes.from_now)
    end
  end

  it "sends them together, then waits an hour before the next" do
    comment_by("Anna", "Love this")
    comment_by("Ben", "Where is this?")
    ActivityEmailJob.drain

    mail = ActionMailer::Base.deliveries.last
    expect(ActionMailer::Base.deliveries.size).to eq(1)
    expect(mail.to).to eq([ creator.email ])
    expect(mail.subject).to eq("2 new comments on thin.ly")
    expect(mail.text_part.decoded).to include("Ben commented on your post:", "“Where is this?”".delete("“”"), "Stop these emails:")
    expect(mail["List-Unsubscribe-Post"].value).to eq("List-Unsubscribe=One-Click")
    expect(creator.notifications.where(emailed_at: nil)).to be_empty

    travel 10.minutes do
      comment_by("Cleo", "Gorgeous")
      expect(ActivityEmailJob.jobs.last["at"]).to be_within(2).of((creator.reload.activity_emailed_at + 1.hour).to_f)
    end
  end

  it "says who and what when there's only one" do
    comment_by("Anna", "Love this")
    ActivityEmailJob.drain
    expect(ActionMailer::Base.deliveries.last.subject).to eq("Anna commented on your post")
  end

  it "leaves out what was read in the bell, and sends nothing when that's everything" do
    comment_by("Anna", "Love this")
    creator.notifications.update_all(read_at: Time.current)
    ActivityEmailJob.drain

    expect(ActionMailer::Base.deliveries).to be_empty
    expect(creator.reload.activity_email_due_at).to be_nil
  end

  it "sends nothing to someone who switched it off" do
    ActivityEmails.set_wanted!(creator, false)
    comment_by("Anna", "Love this")
    expect(ActivityEmailJob.jobs).to be_empty
  end

  it "takes a lost pending send back after an hour" do
    creator.update_columns(activity_email_due_at: 2.hours.ago)
    comment_by("Anna", "Love this")
    expect(ActivityEmailJob.jobs.size).to eq(1)
  end

  describe "the stop link", type: :request do
    let(:token) { ActivityEmails.token_for(creator) }

    it "asks before stopping, since mail scanners open links, and can turn them back on" do
      get "/email/comments/#{token}"
      expect(response.body).to include("Stop emails about comments?")
      expect(ActivityEmails.wanted_by?(creator.reload)).to be(true)

      post "/email/comments/#{token}", params: { confirm: "1" }
      expect(response.body).to include("no more comment emails")
      expect(ActivityEmails.wanted_by?(creator.reload)).to be(false)

      post "/email/comments/#{token}", params: { resume: "1" }
      expect(ActivityEmails.wanted_by?(creator.reload)).to be(true)
    end

    it "stops at once for a mail app's one-click request, and refuses a broken link" do
      post "/email/comments/#{token}"
      expect(response).to have_http_status(:ok)
      expect(ActivityEmails.wanted_by?(creator.reload)).to be(false)

      get "/email/comments/#{token}x"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "the switch in Settings", type: :request do
    include AuthHelpers

    it "turns the email off and on" do
      patch "/api/v1/email_preferences", params: { comments: false }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body).to include("comments" => false)
      expect(ActivityEmails.wanted_by?(creator.reload)).to be(false)

      get "/api/v1/email_preferences", headers: auth_headers(creator)
      expect(response.parsed_body["comments"]).to be(false)
    end
  end
end
