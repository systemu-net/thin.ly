# Model Context Protocol endpoint — Streamable HTTP transport, stateless.
#
#   POST /mcp     one JSON-RPC message (or an array of them) per request,
#                 answered with application/json
#   GET  /mcp     405 — this server opens no server-to-client stream
#   DELETE /mcp   405 — there is no session to end
#
# Authentication is a thin.ly API key: `Authorization: Bearer tly_…`
# (ApiKeyAuthentication signs the key's owner in for the request).
#
#   claude mcp add --transport http thinly https://thin.ly/mcp \
#     --header "Authorization: Bearer tly_…"
class McpController < ApplicationController
  skip_forgery_protection

  # Every MCP call is a POST, including the ones that only read. McpServer
  # refuses the writing tools for a read-only key instead.
  self.read_only_keys_checked_per_operation = true

  def handle
    unless request.post?
      response.set_header("Allow", "POST")
      return head :method_not_allowed
    end

    unless current_user
      response.set_header("WWW-Authenticate", %(Bearer realm="thin.ly MCP"))
      return render json: jsonrpc_error(nil, -32_001, "Send a thin.ly API key: Authorization: Bearer tly_… (create one at #{base_url}/developers)."),
                    status: :unauthorized
    end

    begin
      payload = JSON.parse(request.raw_post)
    rescue JSON::ParserError
      return render json: jsonrpc_error(nil, McpServer::PARSE_ERROR, "Parse error"), status: :bad_request
    end

    server = McpServer.new(user: current_user, base_url: base_url, read_only: current_api_key&.read_only? || false, api_key: current_api_key)

    if payload.is_a?(Array)
      replies = payload.first(20).filter_map { |message| server.handle(message) }
      replies.empty? ? head(:accepted) : render(json: replies)
    else
      reply = server.handle(payload)
      reply ? render(json: reply) : head(:accepted)
    end
  end

  private

  def base_url
    ENV["DEV_HOST"].to_s.chomp("/").presence || request.base_url
  end

  def jsonrpc_error(id, code, message)
    { jsonrpc: "2.0", id: id, error: { code: code, message: message } }
  end
end
