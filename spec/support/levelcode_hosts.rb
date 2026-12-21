# Specs see production's LevelCode hosts (levelcode.ai), whatever the shell or
# config/application.yml says. A developer's machine points LevelCode at a dev
# tunnel; without this, that leaks into every spec that builds a link or routes
# a request by host. A spec that needs other hosts stubs Levelcode::Hosts.current.
module LevelcodeHostsSpec
  ENV_NAMES = %w[LEVELCODE_HOSTS LEVELCODE_ORIGIN].freeze
end

RSpec.configure do |config|
  config.around do |example|
    saved = LevelcodeHostsSpec::ENV_NAMES.to_h { |name| [ name, ENV.delete(name) ] }
    Levelcode::Hosts.instance_variable_set(:@current, nil)
    example.run
  ensure
    saved&.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
    Levelcode::Hosts.instance_variable_set(:@current, nil)
  end
end
