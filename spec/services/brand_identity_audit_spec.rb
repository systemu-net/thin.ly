require "rails_helper"
require "rake"

RSpec.describe BrandIdentityAudit do
  def stub_batches(*batches)
    expect(Profile).to receive(:in_batches).with(of: 500, use_ranges: false) do |&scan|
      expect(ActiveRecord::Base.current_preventing_writes).to be(true)
      batches.each do |rows|
        batch = double("profile batch")
        expect(batch).to receive(:pluck).with(:id, :handle, :display_name).and_return(rows)
        scan.call(batch)
      end
    end
  end

  it "counts independent findings across batches and only emits canonical identifiers" do
    stub_batches(
      [ [ 1, "official-msft-support", " Anthropic AI " ], [ 2, "member_2", nil ] ],
      [ [ 3, "m1cr0s0ft", "Private Name" ], [ 4, "member_4", "Micro.Soft" ] ]
    )
    findings = []
    counts = described_class.new.call { |finding| findings << finding }

    expect(counts).to eq(scanned: 4, protected_handle: 2, brand_display_name: 2, near_match: 0)
    expect(findings).to eq([
      { id: 1, rule: :protected_handle, brand: "microsoft" },
      { id: 1, rule: :brand_display_name, brand: "anthropic" },
      { id: 3, rule: :protected_handle, brand: "microsoft" },
      { id: 4, rule: :brand_display_name, brand: "microsoft" }
    ])
  end

  it "reports single edits and adjacent swaps without making them protected" do
    handles = %w[microsofft micrsoft microzoft microsfot cisco_systemz]
    stub_batches(handles.map.with_index { |handle, i| [ i, handle, nil ] })
    findings = []
    described_class.new.call { |finding| findings << finding }

    expect(findings.map { |row| row[:rule] }).to eq([ :near_match ] * 5)
    expect(findings.map { |row| row[:brand] }).to eq(%w[microsoft microsoft microsoft microsoft cisco])
    handles.each { |handle| expect(HandlePolicy.protected_brand(handle)).to be_nil }
  end

  it "skips ambiguous and partial matches but includes short enrolled names and roles" do
    stub_batches([
      [ 1, "metaa", "Meta" ], [ 2, "msftx", "MSFT" ], [ 3, "alphabett", "Alphabet" ],
      [ 4, "microsofttips", "Microsoft Fan" ], [ 5, "micrzzsoft", "Apple" ],
      [ 6, "apple", nil ], [ 7, "msft", nil ], [ 8, "demo", "Microsoft Support" ]
    ])
    expect(described_class.new.call).to eq(scanned: 8, protected_handle: 2, brand_display_name: 3, near_match: 0)
  end

  describe "thinly:brand_protection:audit" do
    def invoke_task
      Rake.with_application do
        Rake::Task.define_task(:environment)
        load Rails.root.join("lib/tasks/brand_protection.rake")
        Rake::Task["thinly:brand_protection:audit"].invoke
      end
    end

    before do
      stub_batches([ [ 42, "msft-support", "Private Name" ], [ 43, "microsofft", nil ] ])
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("FORMAT", "summary").and_return(format)
    end

    context "by default" do
      let(:format) { "summary" }

      it "prints counts only" do
        counts = { scanned: 2, protected_handle: 1, brand_display_name: 0, near_match: 1 }
        expect { invoke_task }.to output("#{JSON.generate(counts)}\n").to_stdout
      end
    end

    context "with FORMAT=jsonl" do
      let(:format) { "jsonl" }

      it "streams one safe JSON object per finding without extra output" do
        expect { invoke_task }.to output(<<~JSONL).to_stdout
          {"id":42,"rule":"protected_handle","brand":"microsoft"}
          {"id":43,"rule":"near_match","brand":"microsoft"}
        JSONL
      end
    end
  end
end
