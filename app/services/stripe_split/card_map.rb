# frozen_string_literal: true

module StripeSplit
  # Stripe's mapping file from the customer copy (Dashboard → Documents, in the
  # receiving account): which customer and which card in today's account became
  # which in thin.ly's.
  #
  # Stripe keeps customer ids the same in a copy but gives cards new ids, so a
  # customer missing from the file keeps its id, and a card missing from it has
  # no new id. Column names vary between Stripe's exports, so they are found by
  # what they say ("customer" or "payment_method"/"card"/"source", plus
  # "old"/"new") rather than by exact name. A rehearsal in test mode, where there
  # is no customer copy, writes the same shape of file (`thinly:stripe:rehearsal_copy`).
  class CardMap
    # `paths`: one file, or several separated by commas (a second customer copy
    # gives a second file).
    def self.load(paths)
      raise Error, "Set CARD_MAP to the mapping file from Stripe's customer copy." if paths.blank?

      rows = paths.to_s.split(",").map(&:strip).reject(&:empty?).flat_map do |path|
        raise Error, "No mapping file at #{path}." unless File.exist?(path)

        lines = File.readlines(path, chomp: true).reject(&:blank?)
        raise Error, "#{path} is empty." if lines.empty?

        header, *data = lines.map { |line| parse_line(line) }
        data.map { |fields| header.zip(fields).to_h }
      end
      new(rows)
    end

    # One CSV line. Ruby 4 no longer ships the csv library, and these files
    # hold only ids, so a quoted field is the most they need.
    def self.parse_line(line)
      line.scan(/(?:\A|,)(?:"((?:[^"]|"")*)"|([^,]*))/).map { |quoted, plain| (quoted&.gsub('""', '"') || plain).to_s.strip }
    end

    # rows: an array of { header => value } hashes (each file's own headers).
    def initialize(rows)
      @customers = {}
      @cards = {}
      rows.each do |row|
        headers = row.keys.compact.map { |h| [ h, h.to_s.downcase ] }
        customer_old = column(headers, /customer/, /old|source|original/)
        customer_new = column(headers, /customer/, /new|destination|target/)
        card_old = column(headers, /payment_method|card|source_id|pm/, /old|original/)
        card_new = column(headers, /payment_method|card|source_id|pm/, /new|destination|target/)

        @customers[row[customer_old]] = row[customer_new] if customer_old && customer_new && row[customer_old].present?
        @cards[row[card_old]] = row[card_new] if card_old && card_new && row[card_old].present? && row[card_new].present?
      end
    end

    def customer(old_id)
      @customers[old_id].presence || old_id
    end

    def card(old_id)
      return nil if old_id.blank?

      @cards[old_id].presence
    end

    def cards_count = @cards.size

    private

    def column(headers, subject, side)
      headers.find { |(_, name)| name.match?(subject) && name.match?(side) }&.first
    end
  end
end
