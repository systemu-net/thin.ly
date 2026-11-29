module CustomDomains
  # Where a customer's domain gets its HTTPS certificate.
  #
  # Once DNS proves a domain is the customer's and points at thin.ly,
  # CustomDomains::Check asks the edge to get ready for it. The end-to-end HTTPS
  # check still decides "live". When the domain is removed, the edge lets it go
  # (CustomDomainEdgeReleaseJob). CUSTOM_DOMAINS.md, "HTTPS at the edge".
  module Edge
    # What the edge says about one domain.
    #
    # state:
    #   :ready      the certificate is issued; the HTTPS check decides the rest
    #   :issuing    a certificate is on its way
    #   :failed     no certificate, and no new request yet (it waits, then asks again)
    #   :elsewhere  the name is still attached to another CloudFront setup
    #   :error      the edge didn't answer; the next check asks again
    # certificate:  the edge's own word for it ("pending-validation", "issued", …)
    # detail:       what happened, for logs and support
    Status = Data.define(:state, :certificate, :detail) do
      def ready? = state == :ready
    end

    def self.current = Edge::CloudFront.configured? ? Edge::CloudFront.new : Unmanaged.new

    # Local runs and tests, or an edge that needs nothing per domain: a proven
    # domain is ready at once and the HTTPS check decides.
    class Unmanaged
      # Certificate authorities whose CAA permission matters (none to check here).
      def certificate_authorities = []
      def prepare(_domain, now: Time.current) = Status.new(state: :ready, certificate: nil, detail: nil)
      def release(_edge_id) = :done
    end
  end
end
