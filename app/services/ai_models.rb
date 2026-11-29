# Which Claude model does the writing, by plan and by kind of run
# (CopilotRun::KINDS). Paid plans get Claude Opus 5.5 for everything. Free
# gets the faster, cheaper models: Claude Haiku 5.5 for photo captions and alt
# text, Claude Sonnet 5.5 for campaign plans and debriefs. That's what makes
# Free's 30 runs a month (PlanEntitlements) cost cents rather than dollars.
#
# Prices per million tokens, input / output: Opus 5.5 $4 / $20, Sonnet 5.5
# $2 / $10, Haiku 5.5 $0.10 / $0.50 (prompts up to 100K tokens).
module AiModels
  OPUS = :"claude-opus-5-5"
  SONNET = :"claude-sonnet-5-5"
  HAIKU = :"claude-haiku-5-5"

  FREE = {
    "caption" => HAIKU,
    "alt_text" => HAIKU,
    "plan" => SONNET,
    "creative" => SONNET,
    "debrief" => SONNET
  }.freeze

  module_function

  # The model for this user's run. No user (a run nobody's account pays
  # for, such as an admin preview) gets Opus, as before.
  def model_for(user, kind)
    return OPUS unless user && PlanEntitlements.tier(user) == "free"

    FREE.fetch(kind.to_s, OPUS)
  end

  # Haiku 5.5 has no server-side fallback: a request to it must not ask for
  # one (a list of fallback models is a 400).
  def server_fallback?(model) = model.to_sym != HAIKU
end
