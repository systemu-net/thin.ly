# How fast creator pages are for the people who visit them
# (CREATOR_PAGES.md §12): "LCP ≤ 1.8 s, INP ≤ 200 ms, CLS ≤ 0.05 at p75 on
# phones, measured from real visits".
#
# Each visit's browser sends its Core Web Vitals once (onetime
# src/utils/webVitals.ts). Values are counted into fixed-width ranges per day,
# page kind and device, so a p75 can be read back to within one range, and no
# row says anything about a single visit or visitor.
#
#   WebVitals.record!(page: "post", device: "phone", metrics: { "LCP" => 1432.1, "CLS" => 0.02 })
#   WebVitals.report(days: 28)
module WebVitals
  module_function

  # unit    what a stored value means (CLS is kept in thousandths)
  # width   one range, in stored units
  # cap     anything above lands in the top range
  # target  the bar at p75, in stored units; nil = context only
  METRICS = {
    "LCP" => { label: "Largest content shows", unit: "ms", width: 100, cap: 10_000, target: 1_800, scale: 1 },
    "INP" => { label: "Response to taps", unit: "ms", width: 25, cap: 2_000, target: 200, scale: 1 },
    "CLS" => { label: "Layout shift", unit: "score", width: 10, cap: 1_000, target: 50, scale: 1_000 },
    "FCP" => { label: "First content shows", unit: "ms", width: 100, cap: 10_000, target: nil, scale: 1 },
    "TTFB" => { label: "Server answers", unit: "ms", width: 50, cap: 5_000, target: nil, scale: 1 }
  }.freeze
  PAGES = %w[profile post].freeze
  DEVICES = %w[phone desktop].freeze
  # Fewer visits than this and a p75 isn't worth a verdict.
  MIN_SAMPLES = 50
  # Values beyond these aren't measurements; they're mistakes or mischief.
  LIMITS = { "LCP" => 120_000, "INP" => 60_000, "CLS" => 50, "FCP" => 120_000, "TTFB" => 120_000 }.freeze

  # Counts one visit's measurements. Unknown metrics and impossible values
  # are dropped; returns how many were counted.
  def record!(page:, device:, metrics:, on: Date.current)
    return 0 unless PAGES.include?(page) && DEVICES.include?(device)

    now = Time.current
    rows = metrics.to_h.filter_map do |name, value|
      name = name.to_s
      number = Float(value, exception: false)
      next unless METRICS.key?(name) && number&.finite? && number >= 0 && number <= LIMITS.fetch(name)

      { date: on, metric: name, page: page, device: device, bucket: bucket_for(name, number), count: 1, created_at: now, updated_at: now }
    end
    return 0 if rows.empty?

    WebVitalBucket.upsert_all(
      rows, unique_by: :index_web_vital_buckets_once,
            on_duplicate: Arel.sql("count = web_vital_buckets.count + EXCLUDED.count, updated_at = EXCLUDED.updated_at")
    )
    rows.size
  end

  # The start of the range a value falls in, in stored units.
  def bucket_for(name, value)
    config = METRICS.fetch(name)
    stored = (value * config[:scale]).floor
    [ (stored / config[:width]) * config[:width], config[:cap] ].min
  end

  # p75 over `days` days, per metric, device and page kind ("all" included).
  def report(days: 28, to: Date.current)
    from = to - (days - 1)
    rows = WebVitalBucket.where(date: from..to).group(:metric, :page, :device, :bucket).sum(:count)
    {
      days: days,
      from: from.iso8601,
      to: to.iso8601,
      min_samples: MIN_SAMPLES,
      metrics: METRICS.map do |name, config|
        {
          name: name,
          label: config[:label],
          unit: config[:unit],
          target: config[:target] && display(name, config[:target]),
          results: DEVICES.flat_map do |device|
            ([ "all" ] + PAGES).map { |page| result(name, device, page, rows) }
          end
        }
      end
    }
  end

  def result(name, device, page, rows)
    config = METRICS.fetch(name)
    counts = Hash.new(0)
    rows.each do |(metric, row_page, row_device, bucket), count|
      counts[bucket] += count if metric == name && row_device == device && (page == "all" || row_page == page)
    end
    samples = counts.values.sum
    p75 = percentile(counts, 0.75, config[:width])
    verdict =
      if config[:target].nil? || samples.zero? then nil
      elsif samples < MIN_SAMPLES then "too_few"
      elsif p75 <= config[:target] then "pass"
      else "fail"
      end
    { device: device, page: page, samples: samples, p75: p75 && display(name, p75), verdict: verdict }
  end

  # The top of the range where the running count reaches the share asked
  # for: the real percentile is at most this.
  def percentile(counts, share, width)
    total = counts.values.sum
    return nil if total.zero?

    needed = (total * share).ceil
    running = 0
    counts.sort.each do |bucket, count|
      running += count
      return bucket + width if running >= needed
    end
    nil
  end

  # Stored units back to what people read: ms as-is, CLS as a score.
  def display(name, stored)
    scale = METRICS.fetch(name)[:scale]
    scale == 1 ? stored : (stored.to_f / scale).round(3)
  end
end
