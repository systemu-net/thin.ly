require "rails_helper"

# A day's unique viewers are the HyperLogLog's own estimate (PFCOUNT), not a
# count of the times PFADD said a register changed, which undercounts as
# traffic grows.
RSpec.describe PostViews do
  let(:profile) { make_poster(create(:user), handle: "lena") }
  let(:post_record) { publish_post(profile) }

  around { |example| with_fake_redis { example.run } }

  def today = PostDailyStat.find_by!(post: post_record, date: Date.current)

  it "stores the day's distinct viewers as the estimate says" do
    %w[a b a c b].each { |visitor| described_class.record(post_record, visitor: visitor) }

    expect(today).to have_attributes(views: 5, unique_viewers: 3)
  end

  it "takes the estimate itself, whatever PFADD answered" do
    allow($redis).to receive(:pfadd).and_return(false)
    allow($redis).to receive(:pfcount).and_return(41, 42)

    2.times { described_class.record(post_record, visitor: "someone") }

    expect(today).to have_attributes(views: 2, unique_viewers: 42)
  end

  it "never lowers the count when an estimate wobbles down" do
    allow($redis).to receive(:pfcount).and_return(10, 9)

    2.times { described_class.record(post_record, visitor: "someone") }

    expect(today.unique_viewers).to eq(10)
  end

  it "keeps the count as it was when Redis can't say" do
    described_class.record(post_record, visitor: "a")
    allow($redis).to receive(:pfadd).and_raise(Redis::CannotConnectError)

    described_class.record(post_record, visitor: "b")

    expect(today).to have_attributes(views: 2, unique_viewers: 1)
  end
end
