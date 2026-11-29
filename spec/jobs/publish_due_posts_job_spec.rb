require "rails_helper"

# The beats GET /up/jobs listens for (JobsCheck, spec/requests/jobs_health_spec.rb).
# Publishing itself is covered in spec/requests/api/v1/posts_spec.rb.
RSpec.describe PublishDuePostsJob do
  around { |example| with_fake_redis { example.run } }

  let(:now) { Time.zone.parse("2026-11-28 12:00 UTC") }
  let(:profile) { make_poster }

  it "leaves a beat for the check each time it finishes" do
    travel_to(now) { described_class.new.perform }
    expect(JobHeartbeat.last(:publish_due_posts)).to eq(now)
  end

  it "still publishes when the beat can't be written" do
    due = waiting_post(profile, at: now - 1.minute)
    allow($redis).to receive(:setex).and_raise(Redis::CannotConnectError, "Error connecting to Redis")

    travel_to(now) { expect { described_class.new.perform }.not_to raise_error }
    expect(due.reload).to be_published
    expect(JobHeartbeat.last(:publish_due_posts)).to be_nil
  end

  it "leaves no beat when a run fails, so the check notices" do
    allow(Post).to receive(:due).and_raise(ActiveRecord::ConnectionNotEstablished, "database is down")

    travel_to(now) { expect { described_class.new.perform }.to raise_error(ActiveRecord::ConnectionNotEstablished) }
    expect(JobHeartbeat.last(:publish_due_posts)).to be_nil
  end
end
