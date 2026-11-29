# First drafts of the note a rep sends from the cockpit — short, specific to the
# customer's own numbers, and honest about what thin.ly will and won't do. A rep
# reads and edits before sending; nothing here is sent automatically.
module SalesMessages
  module_function

  def app_origin
    ENV["DEV_HOST"].presence || "https://thin.ly"
  end

  # For a paying customer on the save list. `code` is the strongest reason.
  def save(code, name:, clicks:, links:, cancels_on: nil, drop: nil)
    hello = "Hi #{name},"
    activity = clicks.positive? ? "your #{links} thin.ly #{"link".pluralize(links)} got #{fmt(clicks)} #{"click".pluralize(clicks)} in the last two weeks" : nil

    body =
      case code
      when "payment_failing"
        "your last thin.ly payment didn't go through. Your links are still live, and you can update the card in one step here: " \
          "#{app_origin}/settings/billing?fix=card. If something else is going on, just reply and I'll help."
      when "cancel_scheduled"
        [ "I saw your plan is set to end on #{cancels_on}.", activity && "For what it's worth, #{activity}.",
          "If it's about price or timing, I can pause it for up to three months instead, and your links keep working either way. Want me to set that up?" ].compact.join(" ")
      when "clicks_dropped"
        "clicks on your links are down #{drop}% compared with the two weeks before. Happy to look at it with you. A fresh campaign often brings them back, and planning one takes about two minutes."
      when "no_clicks"
        "your links haven't had clicks in four weeks, so your plan isn't earning its keep right now. If you tell me where your audience is, I'll suggest where to share them."
      else
        [ activity ? "#{activity.sub(/\Ayour/, "Your")} while you were away." : "it's been a while since you were last on thin.ly.",
          "Want me to suggest a campaign for the coming weeks?" ].join(" ")
      end

    "#{hello}\n\n#{body.sub(/\A[a-z]/, &:upcase)}\n\n— thin.ly"
  end

  # For a free account showing it would get value from paying.
  def lead(pitch, name:)
    "Hi #{name},\n\n#{pitch[:why]} #{pitch[:offer]}\n\nIf it helps, I can walk you through it in 10 minutes.\n\n— thin.ly"
  end

  def fmt(number)
    ActiveSupport::NumberHelper.number_to_delimited(number)
  end
end
