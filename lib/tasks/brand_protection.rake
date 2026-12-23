namespace :thinly do
  namespace :brand_protection do
    desc "Read-only brand inventory: counts by default, FORMAT=jsonl for profile id, rule and canonical brand"
    task audit: :environment do
      case ENV.fetch("FORMAT", "summary")
      when "summary"
        puts JSON.generate(BrandIdentityAudit.new.call)
      when "jsonl"
        BrandIdentityAudit.new.call { |finding| puts JSON.generate(finding) }
      else
        abort "FORMAT must be summary or jsonl"
      end
    end
  end
end
