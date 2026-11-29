# A creator's hidden words (CREATOR_PAGES.md §11, phase 4): a comment on their
# posts that contains one is held for them to review instead of showing. So is
# one with a common offensive word (config/offensive_words.txt: slurs,
# threats, sexual harassment, urging self-harm), unless they switch that off.
#
# Matching ignores capitals and accents, and sees through the usual tricks:
# digits for letters (b4d), letters spaced out (b.a.d, b a d) and letters
# stretched (baaad). A word matches whole words only, with or without a plural
# s, so "ass" doesn't catch "class". A phrase matches with any spaces or
# punctuation between its words. Anything with symbols or emoji in it matches
# wherever it appears.
module HiddenWords
  LIMIT = 200
  LENGTH = 60

  LEET = { "0" => "o", "1" => "i", "3" => "e", "4" => "a", "5" => "s", "7" => "t", "@" => "a", "$" => "s", "!" => "i" }.freeze
  LEET_CHARS = Regexp.union(LEET.keys)
  APOSTROPHES = "’‘`´ʼ".freeze
  SEPARATOR = "[\\s._*·•\\-]".freeze
  # Three or more single letters or digits with separators between: b.a.d
  SPACED = /(?<![\p{L}\p{N}])(?:[\p{L}\p{N}]#{SEPARATOR}+){2,}[\p{L}\p{N}](?![\p{L}\p{N}])/
  # Letters, digits, spaces and apostrophes only: matched as whole words.
  WORDY = /\A[\p{L}\p{N}' ]+\z/
  OFFENSIVE_FILE = Rails.root.join("config", "offensive_words.txt")

  module_function

  # What holds a comment on this page: => { words: [the owner's hidden words
  # it has], offensive: whether it has a common offensive word and the owner
  # keeps that on }.
  def check(text, profile)
    { words: matches(text, profile.hidden_words), offensive: profile.hide_offensive_comments? && offensive?(text) }
  end

  def offensive?(text)
    return false if text.blank?

    forms = forms_of(text)
    offensive_patterns.any? { |pattern| forms.any? { |form| pattern.match?(form) } }
  end

  # thin.ly's ready-made list, read once.
  def offensive_words
    @offensive_words ||= File.readlines(OFFENSIVE_FILE, chomp: true)
                             .map(&:strip).reject { |line| line.empty? || line.start_with?("#") }.freeze
  end

  def offensive_patterns
    @offensive_patterns ||= offensive_words.filter_map { |word| pattern_for(word) }.freeze
  end

  # The list as it's saved: trimmed, blanks gone, one of each (ignoring
  # capitals and accents), in the creator's order.
  def tidy(list)
    seen = Set.new
    Array(list).filter_map do |entry|
      word = entry.to_s.gsub(/[[:cntrl:]]/, " ").squish
      key = normalize(word)
      next if key.empty? || !seen.add?(key)

      word
    end
  end

  # => the entries of `list` that `text` contains, as the creator wrote them.
  def matches(text, list)
    list = Array(list)
    return [] if list.empty? || text.blank?

    forms = forms_of(text)
    list.select do |word|
      pattern = pattern_for(word)
      pattern && forms.any? { |form| pattern.match?(form) }
    end
  end

  # The text as written, and again with digits read as letters.
  def forms_of(text)
    [ normalize(text), normalize(text.to_s.gsub(LEET_CHARS, LEET)) ].uniq
  end

  def normalize(text)
    text = text.to_s
    text = text.dup.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
    return "" unless text.valid_encoding?

    folded = text.unicode_normalize(:nfkc).downcase(:fold).tr(APOSTROPHES, "'")
    bare = folded.unicode_normalize(:nfd).gsub(/\p{Mn}/, "").unicode_normalize(:nfc)
    joined = bare.gsub(SPACED) { |run| run.gsub(/#{SEPARATOR}+/o, "") }
    joined.gsub(/(\p{L})\1{2,}/, '\1').squish
  rescue ArgumentError, Encoding::CompatibilityError
    ""
  end

  def pattern_for(word)
    norm = normalize(word)
    return nil if norm.empty?
    return Regexp.new(Regexp.escape(norm)) unless norm.match?(WORDY)

    body = norm.split(" ").map { |part| Regexp.escape(part) }.join("[\\s\\p{P}\\p{S}]+")
    plural = norm.match?(/\p{L}\z/) ? "(?:s|es)?" : ""
    Regexp.new("(?<![\\p{L}\\p{N}])#{body}#{plural}(?![\\p{L}\\p{N}])")
  end
end
