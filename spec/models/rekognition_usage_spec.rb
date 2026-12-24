require "rails_helper"

RSpec.describe RekognitionUsage do
  before { stub_const("ENV", ENV.to_h.merge("REKOGNITION_MONTHLY_BUDGET_USD" => "1")) }

  it "allows one million attempts by default, shared across all workers" do
    ENV.delete("REKOGNITION_MONTHLY_BUDGET_USD")
    described_class.reserve!
    described_class.update_all(attempts: 999_999)
    expect { described_class.reserve! }.to change(described_class, :used).to(1_000_000)
    expect { described_class.reserve! }.to raise_error(RekognitionUsage::Exhausted)
  end

  it "blocks zero and malformed budgets before the first reservation" do
    %w[0 -1 10usd 1.5].push("").each do |value|
      ENV["REKOGNITION_MONTHLY_BUDGET_USD"] = value
      expect(described_class.available?).to be(false)
      expect { described_class.reserve! }.to raise_error(RekognitionUsage::Exhausted)
    end
    expect(described_class.used).to eq(0)
  end

  it "keeps usage when the allowance changes and starts fresh next UTC month" do
    described_class.reserve!
    ENV["REKOGNITION_MONTHLY_BUDGET_USD"] = "2"
    expect(described_class.available?(2_000)).to be(false)
    expect(described_class.available?(1_999)).to be(true)
    stub_const("RekognitionUsage::MONTH_SQL", "DATE '2098-01-01'")
    expect { described_class.reserve! }.to change(described_class, :used).from(0).to(1)
  end

  it "will not authorize an attempt that could later roll back" do
    described_class.transaction do
      expect { described_class.reserve! }.to raise_error(ChildSafety::Unavailable, /transaction/)
    end
  end

  context "with independent worker connections" do
    self.use_transactional_tests = false

    it "grants the last attempt exactly once under contention" do
      stub_const("RekognitionUsage::MONTH_SQL", "DATE '2099-01-01'")
      row = described_class.create!(month: Date.new(2099, 1, 1), attempts: 999)
      gate = Queue.new
      workers = 4.times.map do
        Thread.new do
          gate.pop
          described_class.reserve!
          :granted
        rescue RekognitionUsage::Exhausted
          :denied
        end
      end
      workers.size.times { gate << true }
      expect(workers.map(&:value).tally).to eq(granted: 1, denied: 3)
      expect(row.reload.attempts).to eq(1_000)
    ensure
      row&.delete
    end
  end
end
