# Your own domain for short links

Customers put their own name on every link: `go.yourbrand.com/abc` instead of
`thin.ly/abc`. It is the most visible piece of personalisation a link tool can
offer, and in this category it is the first paid feature people ask for.

This file is both the plan the feature was built from and the runbook for
switching it on in production.

## What the customer sees

1. **Settings → Your domain.** An empty state shows their next link both ways,
   `thin.ly/spring` and `go.yourbrand.com/spring`. It suggests a name worked out
   from what thin.ly already knows: the website on their page, then their
   campaign's site. A suggestion looks like `go.yourbrand.com`.
2. **One DNS record.** For a subdomain they add a single CNAME:
   `go` → `k3x9q2m7a1b4.domains.thin.ly`. That one record both points the name at
   thin.ly and proves it is theirs, because the token is unique to their
   account.
   - The page names their DNS provider (read from the domain's NS records) and
     links to that provider's DNS settings.
   - It warns about Cloudflare's orange-cloud proxy.
3. **A progress timeline that fills in by itself.** The steps are Added →
   Your DNS record → Secure connection (HTTPS) → Live.
   - thin.ly checks often at first and then less often, for up to 3 days.
   - Once DNS is right, thin.ly gets the domain's security certificate by
     itself, usually within minutes. If a CAA record on the domain shuts out
     Amazon (thin.ly's certificate provider), the page shows the one record to
     add.
   - The page re-checks while it is open, and "Check now" is always available.
   - An email says when the domain is live.
4. **Live.**
   - New links use the domain automatically, as the default.
   - One button, "Show all my links with go.yourbrand.com", moves existing links
     over.
   - Every place that shows a short link switches to the branded one: the Links
     page, Home, QR codes, the weekly email, campaign reports and the API/MCP.
   - Links already shared as `thin.ly/abc` keep working forever, so nothing
     printed breaks.
5. **Two settings, in plain words.**
   - *Where `go.yourbrand.com` itself goes.* Default: their thin.ly page, or
     their website.
   - *Where a mistyped link goes.* Default: a branded "link not found" page.
6. **If it breaks** (DNS record removed, domain expired), thin.ly notices on its
   regular re-check.
   - Short links fall back to `thin.ly/…` on screen.
   - The owner gets one email that explains the fix.

Free accounts see all of this, with the upgrade at the "Add" step.

## How it works

### Data

`custom_domains`:

| Column | Holds |
|---|---|
| `user_id` | The owner |
| `hostname` | Lowercase, punycode, no port or trailing dot |
| `token` | 12 lowercase characters |
| `status` | `pending` / `securing` / `live` / `broken` |
| `owned_at` | When ownership was first proven |
| `pointed_at` | When DNS first pointed at thin.ly |
| `secured_at` | When HTTPS first worked |
| `live_since` | When the domain went live |
| `last_checked_at`, `next_check_at`, `check_failures` | Check schedule and consecutive failures |
| `last_check` | jsonb: what DNS said, to explain problems in plain words |
| `default` | New links use this domain |
| `root_url` | Where the bare domain goes |
| `not_found_url` | Where a mistyped link goes |
| `edge_id` | The domain's tenant on the CloudFront edge, once one was asked for |
| `edge_requested_at`, `edge_requests` | When a certificate was last asked for, and how many times |

`links.custom_domain_id` holds the domain a link is shown with. Null means
thin.ly.

Hostnames are unique among proven domains only. A partial unique index covers
`owned_at IS NOT NULL`. So someone who adds a domain they don't control can't
block its real owner; whoever proves ownership wins, and the other claims show
"taken".

### Proving ownership and pointing

All checks run from `CustomDomains::Check`, using DNS lookups against public
resolvers.

- **Subdomain.** It is owned *and* pointing when its CNAME is
  `<token>.domains.thin.ly`. A CNAME to plain `domains.thin.ly` only points; it
  then also needs the TXT record below.
- **Apex domain** (`yourbrand.com`). A CNAME isn't allowed at the apex, so it
  needs two records:
  - A records matching the edge IPs (`CUSTOM_DOMAIN_IPS`);
  - TXT `_thinly.yourbrand.com` = `thinly-verify=<token>`.
  Until `CUSTOM_DOMAIN_IPS` is set, apex domains are refused with a plain
  suggestion to use `go.yourbrand.com`.
- **Certificate.** A proven, pointing domain gets its certificate from the edge
  (next sections). A CAA check comes first. The domain's CAA records may allow
  some issuers but none of Amazon's (`amazon.com`, `amazontrust.com`,
  `awstrust.com`, `amazonaws.com`). Then the page asks for
  `0 issue "amazon.com"`, and thin.ly waits instead of spending a certificate
  request.
- **HTTPS check.** The final check fetches
  `https://<hostname>/.well-known/thinly-domain` and expects the app's JSON
  answer for that hostname. That proves DNS, certificate and routing work end to
  end. The fetch has these guards:
  - it connects to the IP the check itself resolved, so DNS rebinding can't
    redirect it;
  - it refuses private, loopback and link-local addresses;
  - 5-second timeouts, and no redirects followed.
- **Check schedule** (`CustomDomainsCheckJob`, every 5 minutes):
  - pending and securing domains are checked at 1, 2, 5, 10 and 30 minutes, then
    hourly for 72 hours;
  - live domains are checked every 6 hours, with one HTTPS look; the edge is
    asked only when that fails;
  - two failures in a row mark a live domain `broken`, and the owner gets one
    email;
  - a later success moves it back to live.

### Serving customers' domains

- **Routing.** A host constraint (`CustomDomainHost`) at the top of
  `config/routes.rb` sends requests for a serving domain to a small set of
  routes, and nothing else:
  - `/` goes to the root URL, or else the owner's thin.ly page;
  - `/.well-known/thinly-domain` answers the HTTPS check;
  - `/:code` resolves a link;
  - anything else goes to the not-found URL, or else a branded "not found" page.
  No app, API or sign-in is reachable on a customer's domain.
- **Whose links resolve.** On a customer's domain only that customer's links
  resolve. Someone else's code returns "not found", so a brand never vouches for
  another account's links. On `thin.ly`, every link resolves exactly as before.
- **Shared redirect logic.** Short codes go through the existing
  `Api::V1::LinksController#lookup_code`. The domain only narrows the link
  lookup, so the unsafe-link block, pause/expiry, routing rules, click logging,
  conversion ids and pixels all behave the same. Its unsafe-link and not-found
  pages are absolute `thin.ly` URLs.
- **Host checks.** Rails' host authorisation (`config.hosts`) lets serving domains
  through with an `exclude:` lambda.
- **The customer's name behind CloudFront.** CloudFront sends the origin's name
  as `Host`, so the edge's function copies the visitor's `Host` into
  `X-Forwarded-Host`. `request.host` reads it.
- **Speed.** Which hosts are serving is cached per process for 60 seconds, so a
  redirect costs no extra database query. Changes take effect within a minute.

### HTTPS at the edge: CloudFront SaaS Manager

Certificates for customers' domains can't come from the app. thin.ly uses Amazon
CloudFront SaaS Manager, so everything stays in AWS.

- **One multi-tenant distribution** (connection mode `tenant-only`) carries
  every customer domain. `bin/rails thinly:custom_domains:edge:setup` makes it:
  - **Origin:** the app, HTTPS only (TLS 1.2): the same origin thin.ly uses.
  - **Caching off** (`CachingDisabled`), so every click reaches the app and is
    counted.
  - **Every viewer header except `Host`** (`AllViewerExceptHostHeader`). That
    includes CloudFront's location and device headers, so clicks on customers'
    domains keep their country, city and device, like clicks on `thin.ly`.
  - **CloudFront Function `thinly-forward-host`** on viewer requests. It copies
    `Host` into `x-forwarded-host`, because CloudFront sends the origin's name
    as `Host` (the origin's certificate is thin.ly's).
  - **HTTP → HTTPS**, HTTP/2 and HTTP/3, GET and HEAD.
- **One connection group** (`thinly-customer-domains`). `domains.thin.ly` and
  `*.domains.thin.ly` point at its routing endpoint (`d….cloudfront.net`).
- **One distribution tenant per proven domain**, named `thinly-<token>`
  (`CustomDomains::Edge::CloudFront`).
  - **When it's made:** the first time DNS proves and points, never for a
    pending claim. It comes with a CloudFront-managed certificate: CloudFront
    asks ACM for it, serves the HTTP validation token itself once the name
    points at CloudFront, and renews it.
  - **Certificate status.** Each check reads it; `issued` hands over to the
    HTTPS check, which decides "live".
  - **Failed certificates.** A certificate that timed out, failed, expired or
    was revoked is asked for again after 15 min, 1 h, 6 h and 24 h. That's 5
    requests at most; after that the logs say a person should look.
  - **"Connected elsewhere".** A name still attached to another CloudFront setup
    (`CNAMEAlreadyExists`) shows this; the customer removes it there. AWS
    documents an `OnDomainTakeover` option, but the Ruby SDK
    (aws-sdk-cloudfront 1.157) doesn't have it yet.
  - **AWS errors never break a check.** The page says "securing" and the next
    look asks again.
  - **Removal.** Removing a domain, or its account, enqueues
    `CustomDomainEdgeReleaseJob`. It disables the tenant, then deletes it a few
    minutes later (CloudFront deletes only disabled tenants), retrying every 5
    minutes for 3 hours.
- **Why customers' CNAME goes through thin.ly.** Their record is
  `go → <token>.domains.thin.ly`, and thin.ly's wildcard CNAME carries that on
  to the routing endpoint.
  - One record both proves ownership and points.
  - thin.ly can move the edge later without anyone changing DNS.
  - AWS documents a CNAME straight to the routing endpoint and says nothing
    either way about a chain, so the runbook's first-real-domain test confirms
    it before launch.
- **Unmanaged edge.** Without `CUSTOM_DOMAIN_DISTRIBUTION_ID` (local runs,
  tests), a proven domain is ready at once and only the HTTPS check decides.

### Branded links everywhere

`Link#shortened_url` returns `https://<domain>/<code>` when the link's domain is
live, and `thin.ly/<code>` otherwise. That one method feeds:
- QR codes;
- the API and MCP answers;
- campaign reports;
- Home's best links;
- the weekly email.

The Links API also returns `short_url`. The frontend stops building
`SHORT_URL + code` itself and uses that answer.

New links take the default live domain unless the request names another one
(`custom_domain_id`). The domain has to be the owner's and live; otherwise the
link is made on thin.ly. A link's domain can be changed in its side panel; this
is safe because every owner's link resolves on both hosts.

### Plans

| Plan | Domains |
|---|---|
| Free | 0 (sees the feature, upgrade at "Add") |
| Creator | 1 |
| Influencer | 3 |
| Business | 10 |

The limit is `PlanEntitlements :custom_domains`, answered with the same 429 +
`upgrade: true` as pixels.

### Security checklist

- **Reserved hosts are refused:**
  - `thin.ly` and its subdomains, and `levelcode.ai`;
  - AWS and CloudFront hostnames, IP addresses, `localhost`;
  - bare public suffixes (`co.uk`, `github.io`), checked against the Public
    Suffix List.
- **Ownership is proven by DNS**, not by being first to type the name.
- **Cross-account links** never resolve on someone else's domain.
- **SSRF guard** on the HTTPS check: resolved-IP pinning, private ranges refused,
  short timeouts, no redirects.
- **No certificate for an unproven name.** A tenant is made only after DNS
  carries the domain's token.
- **Narrow AWS permissions.** The app's role may create tenants, read, update
  and delete them, and read certificate status. Nothing else
  (`deploy/custom-domains/iam-policy.json`). Ops makes the distribution,
  function and connection group once.

## Build plan (each slice verified before the next)

| # | Slice | Proof |
|---|---|---|
| 1 | `CustomDomain` model, hostname rules, plan limits | model specs: normalising, apex/subdomain, reserved, public suffix, limits |
| 2 | DNS + HTTPS check, statuses, schedule, emails | service/job specs with a stubbed resolver and HTTP |
| 3 | Serving on customers' domains, host authorisation | request specs with `Host:` headers (own link, another account's link, root, not found, unsafe, unproven host) and with CloudFront's `X-Forwarded-Host:` |
| 4 | Branded `shortened_url`, QR, API `short_url`, create/update with a domain | model + request specs |
| 5 | Domain API: list/add/check/update/apply to links/remove | request specs |
| 6 | Domain page + Links/Home/QuickShorten/side panel integration | type check, lint, build; browser on desktop, phone and dark mode; `curl` with a `Host:` header against the local app |
| 7 | Runbook, full suite, RuboCop, Brakeman | everything green |
| 8 | CloudFront edge: tenants, certificates, CAA, removal, setup and doctor | specs against the AWS SDK's own API model (`stub_responses` validates every request), check transitions with a fake edge |

## Production runbook

None of this has been run against AWS yet.

Run the AWS steps from a laptop with a profile that may manage CloudFront
(`AWS_PROFILE=<profile>`). A named profile wins over any AWS keys in a local
`.env`.

1. **Keep the feature hidden:** set `CUSTOM_DOMAINS=off` on the app.
2. **Deploy:**
   - deploy the code and run the migrations;
   - check that the `custom_domains_check` cron entry is loaded in Sidekiq.
3. **Make the edge:**
   - `ORIGIN=<app hostname> bin/rails thinly:custom_domains:edge:setup` shows
     the plan; add `CONFIRM=1` to make it.
   - `ORIGIN` is the name CloudFront fetches the app at, and the app's HTTPS
     certificate must cover it (the origin the `thin.ly` distribution uses
     today).
   - It prints the two environment values and the DNS records.
   - Running it again is safe.
4. **DNS** in the `thin.ly` zone:
   - `domains.thin.ly` CNAME `<routing endpoint>`;
   - `*.domains.thin.ly` CNAME `<routing endpoint>`;
   - no CAA record on `thin.ly` or `domains.thin.ly` that leaves Amazon out
     (customers' CNAMEs lead certificate checks into thin.ly's zone). If
     `thin.ly` has CAA records, add `0 issue "amazon.com"`.
5. **App permissions:**
   - attach `deploy/custom-domains/iam-policy.json` (with your account id) to
     the Elastic Beanstalk instance role;
   - AWS doesn't document whether a managed certificate also needs `acm:`
     permissions. If the first tenant fails with `AccessDenied` naming an `acm:`
     action, add exactly that action.
6. **App environment:**
   - `CUSTOM_DOMAIN_DISTRIBUTION_ID=<from setup>`. This switches the CloudFront
     edge on.
   - `CUSTOM_DOMAIN_CONNECTION_GROUP_ID=<from setup>`.
   - `CUSTOM_DOMAIN_TARGET=domains.thin.ly` (the default).
   - Leave `CUSTOM_DOMAIN_IPS` empty. Whole (apex) domains need fixed IPs, which
     on CloudFront means Anycast static IPs on the connection group, priced
     separately. Until then customers use `go.theirdomain.com`.
7. **Doctor:** `bin/rails thinly:custom_domains:edge:doctor` must show every line
   ✓. It is read-only.
8. **Switch on** by removing `CUSTOM_DOMAINS=off`. Don't announce it yet.
9. **First real domain:**
   - On a Creator account, add `go.<a domain you own>` and add the CNAME shown.
   - The timeline should show Securing (tenant made, certificate on its way),
     then Live within about 15 minutes. That proves the CNAME chain validates.
   - If the certificate stays `pending-validation` for an hour, the chain isn't
     accepted. The fallback is a small code change:
     - customers point the name straight at the routing endpoint;
     - a TXT record proves ownership;
     - `CustomDomains::Check` accepts that CNAME as pointing;
     - `CustomDomain#dns_records` shows both records.
   - Open `https://go.<domain>/<code>` and check that the click shows a country.
   - Remove the domain. The tenant leaves the CloudFront console within about
     10 minutes.
10. **Announce.** Ship the pricing and feature lines about own domains at the
    same time.

## Cost

CloudFront pay-as-you-go prices, read on 2026-11-27:
- **Tenants:** the first 10 are free; tenants 11–200 cost $20 a month in total;
  each one over 200 costs $0.10 a month.
- **Requests:** $0.0100 per 10,000 HTTPS requests in the US, after the account's
  first 10 million a month. That free allowance is shared with thin.ly's own
  distribution.
- **Certificates:** managed certificates have no separate price on the page.
- **Data transfer:** a redirect is under 1 KB, so it costs pennies.
- **Plan:** flat-rate CloudFront plans don't cover multi-tenant distributions,
  so this stays on pay-as-you-go.

| Customer domains | Edge cost a month | Per domain | Share of the $9 Creator price |
|---|---|---|---|
| up to 10 | $0 | $0 | 0% |
| 11 | $20 | $1.82 | 20% |
| 50 | $20 | $0.40 | 4.4% |
| 200 | $20 | $0.10 | 1.1% |
| 1,250 (month 12, assumed) | $125 | $0.10 | 1.1% |
| 5,000 | $500 | $0.10 | 1.1% |

- **Clicks** add $0.01 per domain per 10,000 clicks.
- **Other plans:** Influencer ($29 for 3 domains) and Business ($99 for 10) both
  come to about $9.70–9.90 of price per domain, so the $0.10 is about 1% there
  too.
- **At month 12** (assumed: $1.2M ARR ≈ 4,170 payers at the $24 blended price,
  30% with a domain ≈ 1,250 domains), the edge costs about $1,500 a year. That
  is 2.2% of the +$67k ARR the feature is expected to add.

## Revenue

All of this is assumption until the sales cockpit measures it.

- Custom domains are the usual first reason to pay for a link tool. Assume +6%
  self-serve paid conversions, because the upgrade shows at the moment of
  wanting.
- Assume 30% of payers set one up. Their links then carry their own name, which
  makes them slower to leave: assume 15% lower churn for them, so −4.5% blended
  voluntary churn.
- Assume +0.3% a month in expansion from people moving up a plan for more
  domains.
- **To measure:**
  - Free→paid conversions that start on the domain page;
  - the share of payers with a live domain;
  - churn of payers with a domain against payers without one.

From the same model as the other retention features, on top of everything shipped
before it:

| | Monthly churn | ARR, month 12 | Change | ARR, month 24 | Self-serve sales/month for $1M |
|---|---|---|---|---|---|
| Before custom domains | 4.47% | $1.133M | | $2.270M | 208 |
| + custom domains, as assumed | 4.33% | $1.200M | +$67k | $2.438M | 192 |
| + custom domains, half the effect | 4.40% | $1.166M | +$33k | $2.353M | 200 |

Where the +$67k comes from:
- conversions: +$52.7k;
- expansion: +$9.2k;
- churn: +$4.5k in year one (it compounds later).

## Not in v1

- Different short codes per domain (codes stay globally unique).
- Click analytics split by domain.
- Pages (link-in-bio) served at the domain root rather than redirected.
- Buying a domain inside thin.ly.
- Whole (apex) domains on CloudFront. They need Anycast static IPs on the
  connection group, priced separately.
- Taking a domain over automatically from another CloudFront setup (waits for
  `OnDomainTakeover` in the Ruby SDK).
