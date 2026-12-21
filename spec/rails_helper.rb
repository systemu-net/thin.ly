# This file is copied to spec/ when you run 'rails generate rspec:install'
require 'spec_helper'
ENV['RAILS_ENV'] ||= 'test'
# The OpenRouter adapter resolves its key from ENV *or* Rails credentials at construction time
# (`OpenRouterAdapter#initialize`). CI has neither (no OPENROUTER_API_KEY, no master key to decrypt
# credentials), so `.new` would raise before the stubbed HTTP methods run. Every spec stubs the
# adapter's `stream`/`complete`, so this dummy key is never used for a real request — it only lets
# construction succeed hermetically. `||=` keeps a real dev key if one is already exported.
ENV['OPENROUTER_API_KEY'] ||= 'test-openrouter-key'
require_relative '../config/environment'
# Prevent database truncation if the environment is production
abort("The Rails environment is running in production mode!") if Rails.env.production?
# Uncomment the line below in case you have `--require rails_helper` in the `.rspec` file
# that will avoid rails generators crashing because migrations haven't been run yet
# return unless Rails.env.test?
require 'rspec/rails'
require 'support/auth_helpers'
require 'support/fake_redis'
require 'support/campaign_helpers'
require 'support/support_payments_helpers'
require 'support/revenue_helpers'
require 'support/photo_fixtures'
require 'support/post_helpers'
require 'support/membership_helpers'
require 'support/stripe_accounts'
require 'support/levelcode_hosts'
require 'sidekiq/testing'
# Add additional requires below this line. Rails is not loaded until this point!

# Requires supporting ruby files with custom matchers and macros, etc, in
# spec/support/ and its subdirectories. Files matching `spec/**/*_spec.rb` are
# run as spec files by default. This means that files in spec/support that end
# in _spec.rb will both be required and run as specs, causing the specs to be
# run twice. It is recommended that you do not name files matching this glob to
# end with _spec.rb. You can configure this pattern with the --pattern
# option on the command line or in ~/.rspec, .rspec or `.rspec-local`.
#
# The following line is provided for convenience purposes. It has the downside
# of increasing the boot-up time by auto-requiring all files in the support
# directory. Alternatively, in the individual `*_spec.rb` files, manually
# require only the support files necessary.
#
# Rails.root.glob('spec/support/**/*.rb').sort_by(&:to_s).each { |f| require f }

# Checks for pending migrations and applies them before tests are run.
# If you are not using ActiveRecord, you can remove these lines.
begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end
RSpec.configure do |config|
  # Remove this line if you're not using ActiveRecord or ActiveRecord fixtures
  config.fixture_paths = [
    Rails.root.join('spec/fixtures')
  ]

  config.include FactoryBot::Syntax::Methods
  config.include AuthHelpers, type: :request
  config.include Devise::Test::ControllerHelpers, type: :controller
  config.include Devise::Test::IntegrationHelpers, type: :request

  # Configure Sidekiq to use inline mode in tests
  config.before(:each) do
    Sidekiq::Testing.inline!
    # The test environment can see a real ANTHROPIC_API_KEY. No spec may call
    # Claude for posts: specs that test suggestions switch this back on and
    # hand PostCopilot a fake client.
    allow(PostCopilot).to receive(:configured?).and_return(false)
    # Nor for campaigns, nor anywhere a copilot isn't handed a fake client:
    # without the key, building a real client raises Unavailable instead of
    # spending money. (A spec once switched the campaign copilot on without a
    # fake and reached the real API.)
    allow(CampaignCopilot).to receive(:api_key).and_return(nil)
  end

  config.after(:each) do
    Sidekiq::Testing.fake!
  end

  # If you're not using ActiveRecord, or you'd prefer not to run each of your
  # examples within a transaction, remove the following line or assign false
  # instead of true.
  config.use_transactional_fixtures = true

  # You can uncomment this line to turn off ActiveRecord support entirely.
  # config.use_active_record = false

  # RSpec Rails uses metadata to mix in different behaviours to your tests,
  # for example enabling you to call `get` and `post` in request specs. e.g.:
  #
  #     RSpec.describe UsersController, type: :request do
  #       # ...
  #     end
  #
  # The different available types are documented in the features, such as in
  # https://rspec.info/features/7-0/rspec-rails
  #
  # You can also this infer these behaviours automatically by location, e.g.
  # /spec/models would pull in the same behaviour as `type: :model` but this
  # behaviour is considered legacy and will be removed in a future version.
  #
  # To enable this behaviour uncomment the line below.
  # config.infer_spec_type_from_file_location!

  # Filter lines from Rails gems in backtraces.
  config.filter_rails_from_backtrace!
  # arbitrary gems may also be filtered via:
  # config.filter_gems_from_backtrace("gem name")
end
