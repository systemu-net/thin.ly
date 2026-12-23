# Reviewed at deploy time, never populated from a user's website or email.
# Missing or ambiguous entries fail closed at load, not during a claim.
class ProtectedBrand
  attr_reader :handle, :name, :domain
  alias_method :id, :handle

  def initialize(handle, name: handle, domain: nil, strict: true)
    @handle = handle.freeze
    @name = name.freeze
    @domain = domain.freeze
    @strict = strict
    freeze
  end

  def strict? = @strict
  def claimable? = domain.present?

  class << self
    def match(key) = INDEX[key]
    def reserved_handles = NAMES.keys
    def canonical(handle)
      brand = NAMES[handle]
      brand if brand && brand.handle == handle
    end

    private

    def registry
      config = YAML.safe_load_file(Rails.root.join("config/protected_brands.yml"))
      names = {}
      config.fetch("organizations").each do |handle, entry|
        domain = entry.fetch("domain")
        raise ArgumentError, "Invalid domain for #{handle}" unless domain.match?(/\A[a-z0-9-]+(?:\.[a-z0-9-]+)+\z/)
        brand = new(handle, name: entry.fetch("name"), domain: domain)
        [ handle, *entry.fetch("aliases", []) ].each do |key|
          raise ArgumentError, "Duplicate brand #{key}" if names.key?(key)
          names[key] = brand
        end
      end
      %w[protected ambiguous].each do |section|
        config.fetch(section).each do |handle|
          raise ArgumentError, "Duplicate brand #{handle}" if names.key?(handle)
          names[handle] = new(handle, strict: section == "protected")
        end
      end
      config.fetch("aliases").each do |key, handle|
        raise ArgumentError, "Duplicate brand #{key}" if names.key?(key)
        names[key] = names.fetch(handle)
      end
      names.freeze
    end
  end

  NAMES = registry
  INDEX = NAMES.each_with_object({}) do |(name, brand), index|
    key = name.delete("._-")
    raise ArgumentError, "Conflicting brand #{name}" if index.key?(key) && index[key] != brand
    index[key] = brand
  end.freeze
end
