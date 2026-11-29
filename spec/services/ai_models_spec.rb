require "rails_helper"

# Which model writes for whom (AiModels): Free on the cheaper models, paid
# plans on Opus, and never a server-side fallback for Haiku. Nothing here
# reaches the network.
RSpec.describe AiModels do
  # Stands in for Anthropic::Client: records the request, answers with JSON.
  let(:recorder) do
    Class.new do
      attr_reader :request

      def initialize(json) = (@json = json)
      def beta = self
      def messages = self

      def create(**request)
        @request = request
        block = Struct.new(:type, :text).new(:text, @json)
        usage = Struct.new(:input_tokens, :output_tokens).new(10, 10)
        Struct.new(:stop_reason, :content, :model, :usage).new(:end_turn, [ block ], request[:model].to_s, usage)
      end
    end
  end
  let(:free_user) { create(:user) }
  let(:paid_user) { paying_customer(plan: "creator") }

  it "puts Free on Haiku for photos and on Sonnet for campaigns, and paid plans on Opus" do
    expect(described_class.model_for(free_user, "caption")).to eq(:"claude-haiku-5-5")
    expect(described_class.model_for(free_user, "alt_text")).to eq(:"claude-haiku-5-5")
    expect(described_class.model_for(free_user, "plan")).to eq(:"claude-sonnet-5-5")
    expect(described_class.model_for(free_user, "debrief")).to eq(:"claude-sonnet-5-5")
    %w[caption alt_text plan debrief].each do |kind|
      expect(described_class.model_for(paid_user, kind)).to eq(:"claude-opus-5-5")
    end
    expect(described_class.model_for(nil, "plan")).to eq(:"claude-opus-5-5")
  end

  it "never asks Haiku for a server-side fallback" do
    expect(described_class.server_fallback?(:"claude-haiku-5-5")).to be(false)
    expect(described_class.server_fallback?(:"claude-sonnet-5-5")).to be(true)
    expect(described_class.server_fallback?(:"claude-opus-5-5")).to be(true)
  end

  it "sends a Free caption to Haiku and a paid one to Opus, and records which model wrote it" do
    storage = instance_double(MediaStorage::Local)
    allow(storage).to receive(:download) { |_key, to:| File.binwrite(to, "webp-bytes") }

    { free_user => :"claude-haiku-5-5", paid_user => :"claude-opus-5-5" }.each do |user, model|
      client = recorder.new({ caption: "Fresh noodles tonight.", tags: [ "ramen" ] }.to_json)
      PostCopilot.new(user: user, client: client, storage: storage).caption([ ready_photo(user) ], notes: nil)

      expect(client.request[:model]).to eq(model)
      expect(client.request).not_to have_key(:fallbacks)
      expect(user.copilot_runs.last).to have_attributes(kind: "caption", model: model.to_s)
    end
  end
end
