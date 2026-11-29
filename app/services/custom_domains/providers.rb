module CustomDomains
  # Who runs a domain's DNS, read from its nameservers. The page uses it to
  # name the place the customer has to go, link to its DNS settings, and warn
  # about the one setting that trips people up (Cloudflare's proxy).
  module Providers
    LIST = [
      { key: "cloudflare", name: "Cloudflare", match: /ns\.cloudflare\.com\z/, url: "https://dash.cloudflare.com/",
        tip: "Set the record to “DNS only” (grey cloud), not “Proxied” — the proxy hides it from thin.ly." },
      { key: "godaddy", name: "GoDaddy", match: /domaincontrol\.com\z/, url: "https://dcc.godaddy.com/",
        tip: "In GoDaddy, open your domain, then DNS → Add New Record." },
      { key: "namecheap", name: "Namecheap", match: /registrar-servers\.com\z/, url: "https://ap.www.namecheap.com/",
        tip: "In Namecheap, open Domain List → Manage → Advanced DNS → Add New Record." },
      { key: "route53", name: "Amazon Route 53", match: /awsdns-\d+\.(com|net|org|co\.uk)\z/, url: "https://console.aws.amazon.com/route53/",
        tip: "In Route 53, open the hosted zone and choose Create record." },
      { key: "squarespace", name: "Squarespace", match: /(squarespacedns\.com|googledomains\.com)\z/, url: "https://account.squarespace.com/domains",
        tip: "In Squarespace Domains, open DNS → Custom records." },
      { key: "google", name: "Google Cloud DNS", match: /ns-cloud-[a-z0-9]+\.googledomains\.com\z|googlehosted\.com\z/, url: "https://console.cloud.google.com/net-services/dns",
        tip: "In Cloud DNS, open the zone and add a record set." },
      { key: "wix", name: "Wix", match: /wixdns\.net\z/, url: "https://manage.wix.com/account/domains",
        tip: "In Wix, open Domains → Manage DNS Records." },
      { key: "vercel", name: "Vercel", match: /vercel-dns\.com\z/, url: "https://vercel.com/dashboard",
        tip: "In Vercel, open Domains, choose the domain and add a DNS record." },
      { key: "netlify", name: "Netlify", match: /netlify\.com\z/, url: "https://app.netlify.com/",
        tip: "In Netlify DNS, open the domain and add a new record." },
      # NS1 runs DNS for many companies (Netlify DNS among them), so it gets a neutral tip.
      { key: "ns1", name: "NS1", match: /nsone\.net\z/, url: nil,
        tip: "Your DNS runs on NS1 — add the record wherever you manage DNS for this domain (Netlify, if you use Netlify DNS)." },
      { key: "digitalocean", name: "DigitalOcean", match: /digitalocean\.com\z/, url: "https://cloud.digitalocean.com/networking/domains",
        tip: "In DigitalOcean, open Networking → Domains." },
      { key: "hostinger", name: "Hostinger", match: /dns-parking\.com\z|hostinger\.com\z/, url: "https://hpanel.hostinger.com/",
        tip: "In hPanel, open Domains → DNS / Nameservers." },
      { key: "ionos", name: "IONOS", match: /ui-dns\.(com|de|org|biz)\z/, url: "https://my.ionos.com/",
        tip: "In IONOS, open Domains & SSL → DNS." },
      { key: "porkbun", name: "Porkbun", match: /porkbun\.com\z/, url: "https://porkbun.com/account/domainsSpeedy",
        tip: "In Porkbun, open the domain's DNS records." }
    ].freeze

    module_function

    # { key:, name:, url:, tip: } for the first provider whose nameservers
    # match, nil when unknown.
    def for(nameservers)
      found = LIST.find { |provider| Array(nameservers).any? { |ns| provider[:match].match?(ns.to_s.downcase) } }
      found&.except(:match)
    end
  end
end
