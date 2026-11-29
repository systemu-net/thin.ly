# The AWS side of customers' own domains (CloudFront SaaS Manager).
# CUSTOM_DOMAINS.md, "Production runbook". Run with an AWS profile that may
# manage CloudFront: AWS_PROFILE=<profile> bin/rails ...
namespace :thinly do
  namespace :custom_domains do
    namespace :edge do
      desc "Set up the CloudFront edge for customers' domains: ORIGIN=<app hostname> shows the plan; add CONFIRM=1 to make it"
      task setup: :environment do
        origin = ENV["ORIGIN"].to_s.strip.delete_prefix("https://").chomp("/")
        abort "Set ORIGIN to the app's hostname, one its HTTPS certificate covers (e.g. ORIGIN=app.thin.ly)." if origin.blank?

        setup = CustomDomains::Edge::Setup.new
        puts "Plan:"
        setup.plan(origin: origin).each { |step| puts "  - #{step}" }
        unless ENV["CONFIRM"] == "1"
          puts "\nNothing changed. Run again with CONFIRM=1 to make it."
          next
        end

        made = setup.apply!(origin: origin)
        target = CustomDomain.target_host
        puts <<~DONE

          Done. The distribution takes a few minutes to deploy.

          App environment (Elastic Beanstalk):
            CUSTOM_DOMAIN_DISTRIBUTION_ID=#{made[:distribution_id]}
            CUSTOM_DOMAIN_CONNECTION_GROUP_ID=#{made[:connection_group_id]}

          DNS, in the #{PublicSuffix.domain(target, ignore_private: true) || target} zone:
            #{target}      CNAME  #{made[:routing_endpoint]}
            *.#{target}    CNAME  #{made[:routing_endpoint]}

          Then: bin/rails thinly:custom_domains:edge:doctor
        DONE
      end

      desc "Check the CloudFront edge for customers' domains (read-only)"
      task doctor: :environment do
        results = CustomDomains::Edge::Setup.new.doctor
        results.each { |ok, line| puts "#{ok ? '✓' : '✗'} #{line}" }
        failed = results.count { |ok, _| !ok }
        puts failed.zero? ? "\nAll good." : "\n#{failed} to fix (CUSTOM_DOMAINS.md, runbook)."
        exit(1) unless failed.zero?
      end
    end
  end
end
