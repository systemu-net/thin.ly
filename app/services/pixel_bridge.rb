# Decides whether a click should pass through the pixel bridge page, and with
# which pixels.
#
#   bridge = PixelBridge.for(link, country: "DE")
#   bridge.fire  # => [{ "p" => "meta", "id" => "123…" }]   load immediately
#   bridge.ask   # => [{ "p" => "linkedin", "id" => "456…" }] load only if the visitor allows it
#
# Returns nil when there is nothing to fire — the overwhelmingly common case —
# so the caller falls straight through to a plain redirect.
class PixelBridge
  attr_reader :fire, :ask

  def self.for(link, country: nil)
    pixels = link.firing_pixels
    return nil if pixels.empty?

    fire = []
    ask = []
    pixels.each do |pixel|
      entry = { "p" => pixel.provider, "id" => pixel.pixel_id }
      case pixel.decision_for(country)
      when :fire then fire << entry
      when :ask  then ask << entry
      end
    end
    return nil if fire.empty? && ask.empty?

    new(fire, ask)
  end

  def initialize(fire, ask)
    @fire = fire
    @ask = ask
  end

  def ask? = ask.any?
end
