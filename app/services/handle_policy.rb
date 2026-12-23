# Shared by profile validation, the public handle check and signup generation.
module HandlePolicy
  # Compile only reviewed words. Each position accepts the exact letter or
  # its digit, so a "1" can represent i and l independently in the same word.
  DIGITS = {
    "o" => "0", "i" => "1", "l" => "1", "z" => "2", "e" => "3", "a" => "4",
    "s" => "5", "g" => "69", "t" => "7", "b" => "8"
  }.freeze

  def self.lookalike_pattern(word)
    Regexp.new(Regexp.escape(word).gsub(/[a-z]/) { |letter| DIGITS.key?(letter) ? "[#{letter}#{DIGITS[letter]}]" : letter })
  end

  STRICT_KEYS = ProtectedBrand::INDEX.filter_map do |key, brand|
    [ key.length, /\A#{lookalike_pattern(key)}\z/, brand ] if brand.strict?
  end.group_by(&:first).freeze

  AUTHORITY_WORDS = %w[
    official verified real hq team staff admin security trust safety support
    customersupport customerservice customercare service care helpdesk help
    account accounts login signin verify verification recovery recover
    accountrecovery password reset passwordreset resetpassword
    career careers hire hiring job jobs recruiter recruiting recruitment talent hr
    billing payment payments pay finance financial financialservices bank banking
    invoice invoices refund refunds wallet payroll sales investors
    corporate corp global press ceo founder
  ].sort_by { |word| -word.length }.freeze
  AUTHORITY = Regexp.union(AUTHORITY_WORDS)
  AUTHORITY_PREFIX = /\A#{AUTHORITY}/
  AUTHORITY_SUFFIX = /#{AUTHORITY}\z/
  ROLE_VARIANTS = Regexp.union(AUTHORITY_WORDS.map { |word| lookalike_pattern(word) })
  VARIANT_PREFIX = /\A#{ROLE_VARIANTS}/
  VARIANT_SUFFIX = /#{ROLE_VARIANTS}\z/
  REGION = Regexp.union(%w[
    us usa uk gb eu au ca de fr es it br mx in jp cn kr sg nz ae za
    canada europe australia india japan china germany france brazil asia latam emea apac
  ])

  module_function

  def normalize(handle)
    handle.to_s.strip.downcase.delete_prefix("@")
  end

  # Match whole registry keys, never substrings or edit-distance neighbours.
  # An ambiguous name needs an exact key or an explicit authority role.
  def protected_brand(handle)
    handle = normalize(handle)
    key = handle.delete("._-")
    return unless Profile::HANDLE_LENGTH.cover?(key.length) && key.match?(/\A[a-z0-9]+\z/)

    brand = match_key(key)
    return brand if brand

    # Keep the separator for region checks: "meta.us" but not "metaus".
    local = handle.sub(/\A#{REGION}[._-]+/o, "").sub(/[._-]+#{REGION}\z/o, "")
    return if local == handle

    regional = match_key(local.delete("._-"))
    regional if regional&.strict?
  end

  def match_key(key)
    # Try each possible numeric tail, since a brand can itself end in digits
    # and a digit immediately before the tail may stand for a letter.
    candidate = key
    until candidate.empty?
      brand = ProtectedBrand.match(candidate)
      return brand if brand && (candidate == key || brand.strict?)

      authority_stems(candidate, AUTHORITY_PREFIX, AUTHORITY_SUFFIX).each do |stem|
        brand = ProtectedBrand.match(stem)
        return brand if brand
      end

      if candidate.match?(/\d/)
        stems = authority_stems(candidate, VARIANT_PREFIX, VARIANT_SUFFIX)
        [ candidate, *stems ].each do |stem|
          STRICT_KEYS[stem.length]&.each do |_, pattern, entry|
            return entry if pattern.match?(stem)
          end
        end
      end
      break unless candidate.match?(/\d\z/)

      candidate = candidate.chop
    end
    nil
  end
  private_class_method :match_key

  # Check each edge independently: the "pay" in "paypal-support" is part
  # of the brand, but both edges are roles in "official-msft-support".
  def authority_stems(form, prefix_pattern, suffix_pattern)
    prefix = form[prefix_pattern]
    suffix = form[suffix_pattern]
    stems = []
    stems << form.delete_prefix(prefix) if prefix
    stems << form.delete_suffix(suffix) if suffix
    stems << form.delete_prefix(prefix).delete_suffix(suffix) if prefix && suffix
    stems.reject(&:empty?)
  end
  private_class_method :authority_stems

  # The legacy list includes brand names too. Only a matching approval for
  # the literal canonical handle can override one, never a system reservation.
  def restriction(handle, approved_brand: nil)
    return { reason: :reserved } if Profile::CORE_RESERVED_HANDLES.include?(handle)
    return { reason: :locked } if approved_brand && handle != approved_brand.handle

    if (brand = protected_brand(handle))
      return { reason: :reserved } unless brand.claimable?
      return if approved_brand && approved_brand.id == brand.id && handle == brand.handle

      return { reason: :protected, brand_handle: brand.handle, brand_name: brand.name }
    end

    { reason: :reserved } if Profile::RESERVED_HANDLES.include?(handle)
  end

  def availability(handle, owner: nil)
    return { available: true, reason: nil } if owner && handle == owner.handle
    return { available: false, reason: :locked } if owner&.approved_brand
    return { available: false, reason: :too_short } if handle.length < Profile::HANDLE_LENGTH.min
    return { available: false, reason: :too_long } if handle.length > Profile::HANDLE_LENGTH.max
    return { available: false, reason: :invalid } unless handle.match?(Profile::HANDLE_FORMAT)
    blocked = restriction(handle)
    return { available: false, **blocked } if blocked
    return { available: false, reason: :taken } if taken?(handle)

    { available: true, reason: nil }
  end

  def generate(base, fan: false)
    clean = base.to_s.downcase.gsub(/[^a-z0-9_.-]/, "")
    stem = clean[0, fan ? 20 : 28]
    # Check before truncation and before adding any suffix, including a fan's
    # random tail. Never try to make a protected name available by numbering it.
    if stem.length >= 2 && !restriction(clean) && (stem == clean || !restriction(stem))
      if fan
        candidate = "#{stem}-#{SecureRandom.alphanumeric(4).downcase}"
        return candidate unless restriction(candidate) || taken?(candidate)
      else
        return stem unless taken?(stem)

        1.upto(9) do |suffix|
          candidate = "#{stem}#{suffix}"
          break if restriction(candidate)
          return candidate unless taken?(candidate)
        end
      end
    end

    10.times do
      candidate = "member-#{SecureRandom.hex(6)}"
      return candidate unless restriction(candidate) || taken?(candidate)
    end
    raise "Unable to generate an available profile handle"
  end

  def taken?(handle)
    Profile.where("lower(handle) = ?", handle).exists?
  end
  private_class_method :taken?
end
