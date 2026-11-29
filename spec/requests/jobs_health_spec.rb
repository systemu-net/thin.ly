require "rails_helper"

# GET /up/jobs (JobsCheck): what an uptime monitor watches to hear that
# Sidekiq has stopped running jobs or that a scheduled post is late. The beats
# come from PublishDuePostsJob (spec/jobs/publish_due_posts_job_spec.rb).
RSpec.describe "GET /up/jobs", type: :request do
  around { |example| with_fake_redis { example.run } }

  let(:now) { Time.zone.parse("2026-11-28 12:00 UTC") }
  let(:profile) { make_poster }

  def check
    travel_to(now) { get "/up/jobs" }
    response.parsed_body
  end

  it "answers 200 when the publisher ran lately and nothing is late, with no sign-in" do
    JobHeartbeat.beat!(:publish_due_posts, at: now - 1.minute)
    waiting_post(profile, at: now - 2.minutes) # due, and the next run is moments away
    waiting_post(profile, at: now + 1.hour)

    body = check
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(body).to include("status" => "ok", "checked_at" => "2026-11-28T12:00:00Z")
    expect(body["checks"]).to eq(
      "publisher" => { "ok" => true, "last_run_at" => "2026-11-28T11:59:00Z" },
      "scheduled_posts" => { "ok" => true, "late" => 0 }
    )
  end

  it "answers 503 when Sidekiq hasn't run the publisher for more than 5 minutes" do
    JobHeartbeat.beat!(:publish_due_posts, at: now - 6.minutes)

    body = check
    expect(response).to have_http_status(:service_unavailable)
    expect(body["status"]).to eq("behind")
    expect(body.dig("checks", "publisher")).to eq(
      "ok" => false, "last_run_at" => "2026-11-28T11:54:00Z",
      "problem" => "Sidekiq last ran the post publisher 6 minutes ago."
    )
    expect(body.dig("checks", "scheduled_posts", "ok")).to be(true)
  end

  it "answers 503 when there's no sign of the publisher running at all" do
    body = check
    expect(response).to have_http_status(:service_unavailable)
    expect(body.dig("checks", "publisher")).to eq(
      "ok" => false, "last_run_at" => nil,
      "problem" => "No sign of Sidekiq running the post publisher in the last day."
    )
  end

  it "answers 503 when a scheduled post is more than 5 minutes past its time" do
    JobHeartbeat.beat!(:publish_due_posts, at: now - 1.minute)
    waiting_post(profile, at: now - 6.minutes)
    waiting_post(profile, at: now - 2.minutes)

    body = check
    expect(response).to have_http_status(:service_unavailable)
    expect(body.dig("checks", "scheduled_posts")).to eq(
      "ok" => false, "late" => 1,
      "problem" => "1 scheduled post is still waiting more than 5 minutes past its time."
    )
    expect(body.dig("checks", "publisher", "ok")).to be(true)
  end

  it "says Redis can't be reached, without giving away where it lives" do
    allow($redis).to receive(:get)
      .and_raise(Redis::CannotConnectError, "Error connecting to Redis on 10.0.4.7:6379 (Errno::ECONNREFUSED)")

    body = check
    expect(response).to have_http_status(:service_unavailable)
    expect(body.dig("checks", "publisher", "problem")).to eq("Can't reach Redis, so no jobs can run.")
    expect(response.body).not_to include("10.0.4.7")
  end
end
