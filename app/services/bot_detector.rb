# One answer to "is this request a real person?", shared by the redirect (which
# must not show bots an interstitial or hand them a click id) and by ClickJob
# (which must not count them as visitors).
#
# The list covers search crawlers, uptime monitors, headless browsers, HTTP
# libraries and the link-preview fetchers of chat and social apps. That last
# group matters commercially: when a link is pasted into Slack, WhatsApp or
# LinkedIn the app fetches it once to build a preview, and counting that as a
# visitor inflates exactly the numbers a customer is paying to trust.
module BotDetector
  PATTERNS = [
    /bot/i, /crawl/i, /spider/i, /slurp/i, /mediapartners/i, /apis-google/i,
    /lighthouse/i, /pingdom/i, /headless/i,
    /facebookexternalhit/i, /facebookcatalog/i, /whatsapp/i, /slack-imgproxy/i,
    /skypeuripreview/i, /bingpreview/i, /linkpreview/i, /link preview/i, /embedly/i, /quora link/i,
    /vkshare/i, /pinterest\/0\./i, /ia_archiver/i, /google-inspectiontool/i,
    /google-read-aloud/i, /gtmetrix/i, /uptimerobot/i, /statuscake/i, /site24x7/i,
    /phantomjs/i, /scrapy/i, /python-requests/i, /python-urllib/i, /aiohttp/i, /httpx/i,
    /\Acurl\//i, /\AWget\//i, /go-http-client/i, /\AJava\//i, /libwww-perl/i, /node-fetch/i, /axios\//i,
    /okhttp/i, /\Aruby\b/i, /faraday/i, /postmanruntime/i, /insomnia/i
  ].freeze

  module_function

  def bot?(user_agent)
    ua = user_agent.to_s
    return false if ua.blank?

    PATTERNS.any? { |pattern| ua.match?(pattern) }
  end
end
