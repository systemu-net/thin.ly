# What a customer's own domain (go.yourbrand.com) answers besides its short
# codes, which Api::V1::LinksController#lookup_code resolves:
# - `/` sends visitors to the address the customer chose, or else to their
#   thin.ly page;
# - `/.well-known/thinly-domain` answers the end-to-end HTTPS check
#   (CustomDomains::Https);
# - anything else goes to the customer's not-found address, or a short branded
#   page.
#
# Behind the CloudFront edge the customer's name arrives in X-Forwarded-Host
# (the edge's function copies it there), which `request.host` reads.
class CustomDomainHostsController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :load_domain

  def check
    render json: { domain: @domain.hostname, service: "thin.ly" }
  end

  def root
    return redirect_to(@domain.root_url, allow_other_host: true) if @domain.root_url.present?

    handle = @domain.user.profile&.handle
    return redirect_to("#{SalesMessages.app_origin}/@#{handle}", allow_other_host: true) if handle.present?

    not_found
  end

  def not_found
    return redirect_to(@domain.not_found_url, allow_other_host: true) if @domain.not_found_url.present?

    response.set_header("X-Robots-Tag", "noindex, nofollow")
    render "custom_domain_hosts/not_found", layout: false, status: :not_found, formats: :html
  end

  private

  def load_domain
    @domain = CustomDomain.serving_for(request.host)
    head :not_found unless @domain
  end
end
