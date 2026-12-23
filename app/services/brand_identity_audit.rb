# Staff review only. Display names and typos are not handle restrictions.
class BrandIdentityAudit
  BATCH_SIZE = 500
  MIN_DISPLAY_LENGTH = 5
  MIN_TYPO_LENGTH = 6

  def initialize
    @display_names = {}
    @typo_targets = {}
    @typos = {}
    ProtectedBrand.reserved_handles.each do |handle|
      key = handle.delete("._-")
      brand = ProtectedBrand.match(key)
      next unless brand.strict?

      @display_names[key] = brand if key.length >= MIN_DISPLAY_LENGTH || brand.claimable?
      name = display_key(brand.name)
      @display_names[name] = brand if name.length >= MIN_DISPLAY_LENGTH
      index_typos(key, brand) if key.length >= MIN_TYPO_LENGTH
    end
  end

  def call
    counts = { scanned: 0, protected_handle: 0, brand_display_name: 0, near_match: 0 }
    ActiveRecord::Base.while_preventing_writes do
      Profile.in_batches(of: BATCH_SIZE, use_ranges: false) do |batch|
        batch.pluck(:id, :handle, :display_name).each do |id, handle, display_name|
          counts[:scanned] += 1
          each_match(handle, display_name) do |rule, brand|
            counts[rule] += 1
            yield({ id: id, rule: rule, brand: brand.handle }) if block_given?
          end
        end
      end
    end
    counts
  end

  private

  def each_match(handle, display_name)
    if (brand = HandlePolicy.protected_brand(handle))
      yield :protected_handle, brand
    elsif (brand = near_match(handle))
      yield :near_match, brand
    end

    key = display_key(display_name)
    brand = @display_names[key]
    candidate = HandlePolicy.protected_brand(key) if !brand && key.length >= MIN_DISPLAY_LENGTH
    brand ||= candidate if candidate&.claimable?
    yield :brand_display_name, brand if brand
  end

  def display_key(name)
    HandlePolicy.normalize(name).gsub(/[[:space:]._-]/, "")
  end

  # Index one missing letter, one masked substitution or an adjacent swap
  # once per registry key, so lookup never scans the registry per profile.
  def index_typos(key, brand)
    @typo_targets[key] = brand
    each_variant(key) do |shortened, masked|
      @typos[shortened] = brand
      @typos[masked] = brand
    end
    (key.length - 1).times do |i|
      swapped = key.dup
      swapped[i, 2] = key[i, 2].reverse
      @typos[swapped] = brand
    end
  end

  def near_match(handle)
    key = HandlePolicy.normalize(handle).delete("._-")
    return unless key.length.between?(MIN_TYPO_LENGTH, Profile::HANDLE_LENGTH.max) && key.match?(/\A[a-z0-9]+\z/)
    return @typos[key] if @typos.key?(key)

    each_variant(key) do |shortened, masked|
      # Removing an extra character must give an exact key, not another typo.
      brand = @typo_targets[shortened] || @typos[masked]
      return brand if brand
    end
    nil
  end

  def each_variant(key)
    key.length.times do |i|
      left = key[0...i]
      right = key[(i + 1)..]
      yield left + right, left + "*" + right
    end
  end
end
