module Api
  module V1
    # The "Your domain" page: list, add, check now, settings, show every link
    # with the domain, remove. CUSTOM_DOMAINS.md has the whole design.
    class CustomDomainsController < ApplicationController
      before_action :authenticate_user!
      skip_before_action :verify_authenticity_token
      before_action :ensure_enabled, only: %i[create check apply]
      before_action :set_domain, only: %i[update destroy check apply]

      # A user-pressed "Check now" looks again at most this often.
      RECHECK_AFTER = 10.seconds

      def index
        domains = current_user.custom_domains.order(default: :desc, created_at: :asc).to_a
        counts = current_user.links.where(custom_domain_id: domains.map(&:id)).group(:custom_domain_id).count
        render json: {
          enabled: CustomDomain.enabled?,
          domains: domains.map { |domain| domain_json(domain, counts[domain.id].to_i) },
          plan: {
            tier: PlanEntitlements.tier(current_user),
            limit: PlanEntitlements.limit(current_user, :custom_domains),
            used: domains.size,
            first_tier: PlanEntitlements.first_tier_with(:custom_domains)
          },
          target: CustomDomain.target_host,
          apex_supported: CustomDomain.edge_ips.any?,
          suggestion: suggestion,
          example_code: current_user.links.order(created_at: :desc).pick(:lookup_code) || "spring24",
          links_total: current_user.links.count
        }
      end

      def create
        unless PlanEntitlements.allowed?(current_user, :custom_domains)
          return render json: { error: limit_message, upgrade: true }, status: :too_many_requests
        end

        domain = current_user.custom_domains.build(hostname: params.require(:custom_domain)[:hostname])
        domain.default = current_user.custom_domains.where(default: true).none?
        domain.next_check_at = Time.current
        if domain.save
          render json: { domain: domain_json(domain, 0) }, status: :created
        else
          render json: { errors: domain.errors.full_messages }, status: :unprocessable_content
        end
      end

      # Look now (the page asks on open and every little while until it's live).
      def check
        if @domain.last_checked_at.nil? || @domain.last_checked_at < RECHECK_AFTER.ago
          CustomDomains::Check.call(@domain)
        end
        render json: { domain: domain_json(@domain.reload, @domain.links.count) }
      end

      def update
        attributes = params.require(:custom_domain).permit(:root_url, :not_found_url, :default)
        CustomDomain.transaction do
          if ActiveModel::Type::Boolean.new.cast(attributes[:default])
            current_user.custom_domains.where.not(id: @domain.id).where(default: true).update_all(default: false)
          end
          @domain.update!(attributes)
        end
        render json: { domain: domain_json(@domain, @domain.links.count) }
      rescue ActiveRecord::RecordInvalid
        render json: { errors: @domain.errors.full_messages }, status: :unprocessable_content
      end

      # "Show all my links with go.yourbrand.com": safe, because every link
      # keeps working on thin.ly too.
      def apply
        return render json: { errors: [ "#{@domain.hostname} isn't live yet" ] }, status: :unprocessable_content unless @domain.live?
        unless PlanEntitlements.limit(current_user, :custom_domains).positive?
          return render json: { error: limit_message, upgrade: true }, status: :too_many_requests
        end

        moved = current_user.links.where.not(custom_domain_id: @domain.id).or(current_user.links.where(custom_domain_id: nil))
                            .update_all(custom_domain_id: @domain.id, updated_at: Time.current)
        render json: { moved: moved, domain: domain_json(@domain, @domain.links.count) }
      end

      def destroy
        @domain.destroy!
        if @domain.default
          current_user.custom_domains.live.order(:created_at).first&.update!(default: true)
        end
        head :no_content
      end

      private

      def ensure_enabled
        return if CustomDomain.enabled?

        render json: { error: "Own domains are being switched on — they'll be here soon." }, status: :service_unavailable
      end

      def set_domain
        @domain = current_user.custom_domains.find_by(id: params[:id])
        render json: { error: "Domain not found" }, status: :not_found unless @domain
      end

      def limit_message
        limit = PlanEntitlements.limit(current_user, :custom_domains)
        return "Links on your own domain come with the #{PlanEntitlements.first_tier_with(:custom_domains).capitalize} plan." if limit.zero?

        PlanEntitlements.upgrade_message(current_user, :custom_domains)
      end

      # "go.<their website>" — worked out from what thin.ly already knows.
      def suggestion
        sources = [ current_user.profile&.website, current_user.link_campaigns.guided.order(created_at: :desc).pick(:destination_url) ]
        host = sources.compact_blank.filter_map { |url| URI.parse(url.to_s.match?(%r{\A[a-z]+://}i) ? url : "https://#{url}").host rescue nil }.first
        return nil if host.blank?

        registered = PublicSuffix.domain(host.downcase.delete_prefix("www."), ignore_private: true)
        registered && !CustomDomain.reserved?(registered) ? "go.#{registered}" : nil
      rescue PublicSuffix::Error
        nil
      end

      def domain_json(domain, links_count)
        check = domain.last_check || {}
        {
          id: domain.id,
          hostname: domain.hostname,
          status: domain.status,
          default: domain.default,
          apex: domain.apex?,
          records: domain.dns_records,
          root_url: domain.root_url,
          not_found_url: domain.not_found_url,
          owned_at: domain.owned_at,
          pointed_at: domain.pointed_at,
          secured_at: domain.secured_at,
          live_since: domain.live_since,
          created_at: domain.created_at,
          last_checked_at: domain.last_checked_at,
          next_check_at: domain.next_check_at,
          check: {
            owned: check["owned"], pointing: check["pointing"], secure: check["secure"], problem: check["problem"],
            cname: check["cname"], addresses: check["addresses"], provider: check["provider"],
            certificate: check["certificate"], caa: check["caa"]
          },
          links_count: links_count
        }
      end
    end
  end
end
