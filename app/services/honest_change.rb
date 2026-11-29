# How a number moved against the period before, said honestly: a percentage
# only when the earlier number is big enough for one to mean something
# ("up from 8 last week", not "+50%"). Shared by Home and the Links page so the
# two never describe the same week in different words.
module HonestChange
  # Below this many in the earlier period, a percentage says more about the
  # small base than the change, so the comparison is given as "up from N".
  PERCENT_FROM = 20

  module_function

  # { direction: "up" | "down" | "flat", text: } or nil when both are zero.
  def compare(current, before, period)
    return nil if current.zero? && before.zero?
    return { direction: "up", text: "new — none #{period}" } if before.zero?
    return { direction: "down", text: "none — #{delimited(before)} #{period}" } if current.zero?
    return { direction: "flat", text: "same as #{period}" } if current == before

    direction = current > before ? "up" : "down"
    text =
      if before < PERCENT_FROM
        "#{direction} from #{delimited(before)} #{period}"
      else
        "#{direction == "up" ? "+" : "−"}#{(((current - before).abs * 100.0) / before).round}% vs #{period}"
      end
    { direction: direction, text: text }
  end

  def delimited(number) = ActiveSupport::NumberHelper.number_to_delimited(number)
end
