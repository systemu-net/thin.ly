# Creates a short link the way the dashboard does — safety scan queued, QR code
# queued, counted against the plan — for callers that are not the links
# controller (the MCP server, background imports).
class LinkCreator
  def self.call(user:, url:, attributes: {})
    link = Shortener.new(url, user.id, attributes).generate_short_link
    return link if link.errors.any? || !link.persisted?

    user.plan.api_requests.create(logable: link)
    begin
      LinkScannerJob.perform_async(link.id)
      QrCodeGeneratorJob.perform_async(link.id)
    rescue StandardError => e
      Rails.logger.error("[LinkCreator] could not enqueue link jobs: #{e.class}: #{e.message}")
    end
    link
  end
end
