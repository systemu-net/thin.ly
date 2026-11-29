# Deploying the personal-page release

Everything built from 2026-11-26 to 2026-11-28 is still uncommitted in both
repos. This is the order to ship it in. Work from top to bottom: each step says
how to tell it worked. Written on 2026-11-28 from the code as it stands then.

## What ships

- **The site, refocused on the personal page.** Home, features, pricing, about,
  resources, contact, the legal pages, sign-up and sign-in, and the app menu.
- **Yearly prices of $84, $288 and $984.** They were $90, $290 and $990.
- **Campaigns:** guided campaigns, conversion tracking (`/t.js`), API keys and
  the MCP server (`/mcp`).
- **Retention and sales:**
  - pause and save offers;
  - failed-payment recovery;
  - the Monday "Your week on thin.ly" email and the first-week emails;
  - the sales cockpit.
- **Creator pages:**
  - photos, posts, highlights, the cover photo and the posts calendar;
  - memberships;
  - follows, likes, saves and comments, the bell and the Following feed;
  - #tags and search, and hidden words.

  **These stay hidden until `CREATOR_FEATURES` is set** (step G4).
- **Tips paid into each creator's own Stripe account** (Stripe Connect).
  **Hidden until `SUPPORT_PAYMENTS_ENABLED=true`** (step G2).
- **Customers' own domains for short links.** **These are on by default**, so
  step C8 hides them with `CUSTOM_DOMAINS=off` until the CloudFront side exists.
- **Accounts and safety:** fan accounts (sign in with an emailed code), reports
  and blocks.
- **The browser extension** (`extension/`). It isn't published, and the site
  doesn't mention it.

## Where things stand (2026-11-28)

| | thin.ly (backend) | onetime (frontend) |
|---|---|---|
| Last commit | `develop` @ `33a84f1` | `develop` @ `0f76e2a` |
| Uncommitted | 74 changed, 580 new files | 61 changed, 20 deleted, 202 new |
| Database | 42 new migrations, `20261126100001` to `20261128183001`. The last committed one is `20260729022150`. | — |
| Checks | On Ruby 4.0.10: 2,629 specs, 0 failures. RuboCop: no offenses. Brakeman 8.1.1: 0 warnings, exit 0 the way CI runs it. | ESLint: 0 errors (46 warnings). Tests pass. The build passes. |

## How a deploy works here

**Backend**
- You run `eb deploy` from this machine. `.elasticbeanstalk/config.yml` points it
  at environment `Thinly-env`, AWS profile `thinly-prod`, region us-east-1.
- It ships **the last commit only** (`sc: git`). Uncommitted files never reach
  production.

**Frontend**
- A push to `onetime`'s `develop` starts the `update-ui` workflow. The workflow:
  1. lints and builds the UI;
  2. copies the build into thin.ly (`app/assets/interface` and the UI page);
  3. opens the thin.ly pull request "feat: Auto update UI from onetime repo".
- Merging that pull request puts the new UI into the next `eb deploy`.
- In production the frontend always calls `https://thin.ly`, so it needs no new
  settings.

**Migrations**
- Elastic Beanstalk's Ruby platform runs `rake db:migrate` during a deploy
  unless `RAILS_SKIP_MIGRATIONS=true`. The July migration (`d1f1715`) relied on
  this.
- Step C9 confirms it.

**Sidekiq**
- It runs on every instance as a systemd service. The deploy hooks restart it.
- It reads its settings only when it starts. **`eb setenv` doesn't restart it**,
  because the repo has no `.platform/confighooks`. After every `eb setenv`,
  restart it yourself ([appendix](#appendix-commands-on-production)).
- It loads the scheduled jobs from `config/schedule.yml` when it starts.

**Ruby**
- Production gets its Ruby from the Elastic Beanstalk platform, not from
  `.ruby-version`. Since 26 November it has run "Ruby 4.0 running on 64bit
  Amazon Linux 2023" version 4.15.4, which ships Ruby 4.0.10.
- Automatic platform updates are on: minor and patch versions, Thursdays from
  01:13 UTC, taking about ten minutes. Don't start a deploy near that window,
  because Elastic Beanstalk runs one operation at a time.
- `.ruby-version` only sets the Ruby for this Mac and for CI. Keep it on
  production's version (A2).

---

## A. Before you commit (about 20 minutes)

### A1. Keep two things out of the release

- `games/matrix-reloaded/` (152 files). The app doesn't use it; give it a repo
  of its own if you want to keep it.
- `.claude/launch.json` holds local preview settings.

Everything else ships, including these easy-to-miss files:
- `config/offensive_words.txt` (the comment filter reads it);
- `app/assets/tracking/t.js`;
- `public/og/thinly-share.png`, `public/favicon.svg` and
  `public/apple-touch-icon.png`;
- `deploy/custom-domains/iam-policy.json`;
- `extension/`;
- the docs.

### A2. Let CI's Brakeman job pass

CI runs `bin/brakeman --no-pager`. Two things made it fail.

1. **Done on 2026-11-28: Brakeman 8.1.1.** `bin/brakeman` adds
   `--ensure-latest`, so it exits with 5 whenever a newer Brakeman is out. The
   bump changed only Brakeman's line in `Gemfile.lock`. If it exits with 5
   again before you commit, repeat it:

   ```bash
   bundle update brakeman --conservative
   ```

2. **Done on 2026-11-28: Ruby 4.0.10 on this Mac and in CI.** Brakeman 8.1.1
   warned about `.ruby-version` (then 4.0.5) and exited with 3. Ruby's
   [18 November advisory](https://www.ruby-lang.org/en/news/2026/11/18/multiple-vulnerabilities-in-regexp-and-string/)
   fixes seven memory-safety bugs in regular expressions and in changing the
   case of strings, among them CVE-2026-132825. Some can be used to run code
   remotely. Every Ruby from 4.0.0 to 4.0.9 is affected.

   Production already runs the fix: the automatic update on 26 November moved
   it to platform 4.15.4, which ships Ruby 4.0.10. This Mac moved to the same
   version with:

   ```bash
   brew upgrade ruby-build
   ```

   ```bash
   rbenv install 4.0.10
   ```

   ```bash
   RBENV_VERSION=4.0.10 bundle install
   ```

   ```bash
   rbenv local 4.0.10
   ```

   `.ruby-version` now says 4.0.10. CI's `ruby/setup-ruby` reads that file, so
   CI moves too once it's committed. The new Ruby also added `arm64-darwin-27`
   (this Mac's macOS) to the lockfile's platforms, which is harmless. A local
   Rails server started before the switch keeps the old Ruby until it restarts.

With both done, `bin/brakeman --no-pager` reports 0 security warnings and exits
with 0.

### A3. Expect a possible GitHub push warning

`extension/tests/core.test.js:283` contains a made-up `sk_live_…` key, used to
check that the extension refuses Stripe keys. If GitHub's push protection
blocks the push, open the link it prints and choose "It's used in tests".

### A4. Run the checks again if anything changed

In thin.ly:

```bash
LEVELCODE_HOSTS="levelcode.ai,www.levelcode.ai" LEVELCODE_ORIGIN="https://levelcode.ai" bundle exec rspec
```

```bash
bin/rubocop
```

```bash
bin/brakeman --no-pager
```

This is the command CI runs. Once A2 is done it should report 0 security
warnings and exit with 0.

The `LEVELCODE_*` values only work around the local `.env`; CI doesn't need them.

In onetime, with Node 24.17.0:

```bash
npx eslint . && npm test && npm run build
```

## B. Commit and merge (backend first)

The work from many sessions touches the same files (`routes.rb`, `user.rb`,
`profile.rb` and others), so one commit per repo is the honest shape.

### B1. Backend

```bash
cd thin.ly
git switch -c release/personal-pages
git add -A -- . ':!games' ':!.claude/launch.json'
git status --short | grep '^??'   # only games/ and .claude/ should be left
git commit -m "Personal-page release: creator pages, tips, memberships, campaigns, retention, site refocus"
git push -u origin release/personal-pages
```

1. Open a pull request into `develop`.
2. CI runs RSpec on PostgreSQL 13 (every migration, from scratch), RuboCop and
   Brakeman.
3. Merge when it's green.

### B2. Frontend

```bash
cd onetime
git switch -c release/personal-pages
git add -A
git commit -m "Personal-page release: new site design, creator pages, earnings, social"
git push -u origin release/personal-pages
```

1. Open a pull request into `develop` and merge it.
2. The push to `develop` runs `update-ui` (GitHub → Actions). Its lint and build
   must pass.
3. The workflow then opens or updates the thin.ly pull request **"feat: Auto
   update UI from onetime repo"**. Merge it into thin.ly's `develop`.

### B3. Pull the merged code

```bash
cd thin.ly && git switch develop && git pull && git log --oneline -5
```

Both merges (the release and the UI) should be in the log.

## C. Prepare production (before the deploy; customers see none of this)

### C1. Rehearse the money in Stripe test mode (recommended, about 1 hour)

No Stripe call in this release has run against real Stripe yet: the specs stub
it.
- Your local server charges real cards today (live keys in `.env`). Swap in
  `sk_test_…` keys for this run, and put the live keys back afterwards.
- **Tips:** follow SUPPORT_SETUP.md → "Try it end to end in Stripe TEST mode".
- **Memberships:** follow CREATOR_PAGES.md → Phase 3 → "Before production",
  step 4. That's joining, renewing with a test clock, a failed payment, recovery,
  cancelling and a refund.
- **Plans:** try pause, 50% off, the cheaper plan, the yearly switch and the card
  update (RETENTION_AND_SALES.md, step 10).

### C2. Look at the database

Use the [production console](#appendix-commands-on-production) or psql.

- **`pg_trgm`:** the search migration runs `CREATE EXTENSION pg_trgm`.
  - If the app connects as the RDS master user, there's nothing to do.
  - Otherwise, create it once as the master user:
    `CREATE EXTENSION IF NOT EXISTS pg_trgm;`
- **Size of `clicks`:**
  `SELECT reltuples::bigint FROM pg_class WHERE relname = 'clicks';`
  - The first-week migration (`20261127000001`) reads every non-bot click once to
    fill `users.first_click_at`. At millions of rows, expect it to take a while
    inside the deploy.
- **`links`:** the custom-domain migration indexes `links` without
  `CONCURRENTLY`. New links wait while that index builds.

### C3. Stripe: the yearly prices (must happen before the deploy)

The new site quotes $84, $288 and $984 a year. Stripe charges whichever price
holds the lookup key.
- Move the keys **before** the deploy.
- In the gap, the old site says $90 while Stripe charges $84, which favours the
  customer. Never let the gap run the other way.

Create each new yearly price and let it take over the key:

```bash
stripe prices create --live -d product=<Creator product id> -d currency=usd -d unit_amount=8400 -d "recurring[interval]=year" -d lookup_key=creator_year -d transfer_lookup_key=true
```

```bash
stripe prices create --live -d product=<Influencer product id> -d currency=usd -d unit_amount=28800 -d "recurring[interval]=year" -d lookup_key=influencer_year -d transfer_lookup_key=true
```

```bash
stripe prices create --live -d product=<Business product id> -d currency=usd -d unit_amount=98400 -d "recurring[interval]=year" -d lookup_key=business_year -d transfer_lookup_key=true
```

Check the result:

```bash
stripe prices list --live -d "lookup_keys[]=creator_year" -d "lookup_keys[]=influencer_year" -d "lookup_keys[]=business_year"
```

It should show 8400, 28800 and 98400.
- The monthly keys (`creator`, `influencer`, `business`) don't change.
- Don't delete the old yearly prices. Today's yearly customers stay on them, and
  they're your way back (H).

### C4. Stripe: billing portal, retries and the plan webhook

- **Portal.** Create a portal configuration with cancelling turned off, so
  cancellations go through thin.ly's own flow, which asks why and makes offers.
  - With the API: `features[subscription_cancel][enabled]=false`, with card update
    and invoice history on.
  - Keep its id (`bpc_…`) for `STRIPE_PORTAL_CONFIGURATION`.
- **Failed payments.** In Stripe's revenue-recovery settings:
  - turn Smart Retries on;
  - choose "cancel the subscription" for when all retries fail, so the ledger
    records the loss.
- **Plan webhook** (`https://thin.ly/api/v1/webhooks`, events on your own
  account):
  - add `customer.updated`;
  - keep `invoice.paid`, `invoice.payment_failed`,
    `customer.subscription.updated` and `customer.subscription.deleted`.

### C5. Stripe Connect (tips and memberships)

1. **Turn on Connect.** Choose **Standard** accounts, then fill in the platform
   profile and branding. Stripe won't create connected accounts until you do.
2. **Add a webhook endpoint** at `https://thin.ly/api/v1/webhooks/connect`. Set
   it to listen to **events on connected accounts** (not your own account), with
   these 13 events:
   - `checkout.session.completed`
   - `checkout.session.async_payment_succeeded`
   - `checkout.session.async_payment_failed`
   - `checkout.session.expired`
   - `customer.subscription.created`
   - `customer.subscription.updated`
   - `customer.subscription.deleted`
   - `invoice.paid`
   - `invoice.payment_succeeded`
   - `invoice.payment_failed`
   - `invoice_payment.paid`
   - `charge.refunded`
   - `account.updated`
3. **Keep its signing secret** (`whsec_…`) for
   `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET`.

Leave the plan webhook as it is. The code ignores Connect events that arrive
there, and a spec covers that.

### C6. AWS: storage for creator-page photos

Post photos and cover photos need storage of their own. Until `MEDIA_BUCKET` is
set, production refuses photo uploads with "Photos are being switched on…".

1. **Bucket.**
   - Make it private, with Block Public Access on.
   - Browsers upload straight into it, so it needs this CORS rule:

     ```json
     [{ "AllowedOrigins": ["https://thin.ly"], "AllowedMethods": ["PUT"], "AllowedHeaders": ["*"], "MaxAgeSeconds": 3000 }]
     ```

   - The app uses three key prefixes:
     - `media/uploads/` holds raw uploads and must never be public;
     - `media/public/`;
     - `media/private/` (members-only photos).
2. **Signing key**, for members-only photos:

   ```bash
   openssl genrsa -out media-cdn.pem 2048 && openssl rsa -in media-cdn.pem -pubout -out media-cdn.pub.pem
   ```

   - In CloudFront → Public keys, create a key from `media-cdn.pub.pem`. Its id
     (`K…`) is `MEDIA_CDN_KEY_PAIR_ID`.
   - Then create a key group that contains it.
3. **CDN.** A CloudFront distribution for `media.thin.ly`:
   - an ACM certificate in us-east-1;
   - a DNS CNAME from `media.thin.ly` to the distribution;
   - the bucket as its origin, with Origin Access Control, plus the bucket
     policy CloudFront offers to add;
   - a behavior for `media/public/*` that's open to everyone;
   - the default behavior (`*`, which covers `media/private/` and
     `media/uploads/`) restricted to the key group;
   - a response-headers policy that allows `GET` from `https://thin.ly`.
     Share-to-story images draw the photo from here; without it, they show only
     the name and link.

   The distribution's id (`E…`) is `MEDIA_CDN_DISTRIBUTION_ID`.
4. **The private key goes into Secrets Manager**, as a single line, not into a
   plain environment property (C8 explains why):

   ```bash
   aws secretsmanager create-secret --profile thinly-prod --region us-east-1 --name thinly/media-cdn-private-key --secret-string "$(awk 'NF {printf "%s\\n", $0}' media-cdn.pem)"
   ```

   Then take `media-cdn.pem` off your laptop, into your password manager for
   instance.

### C7. AWS: permissions

**Which AWS identity the app uses**
- Check: `eb printenv Thinly-env | grep -c AWS_ACCESS_KEY_ID`.
- If it prints **1**, every AWS call goes out with those keys. Give their IAM
  user the whole policy below.
- If it prints **0**:
  - photo storage uses the keys in the Rails credentials if there are any, and
    the instance role if not;
  - Rekognition and CloudFront always use the instance role.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"], "Resource": "arn:aws:s3:::<MEDIA_BUCKET>/*" },
    { "Effect": "Allow", "Action": "s3:ListBucket", "Resource": "arn:aws:s3:::<MEDIA_BUCKET>" },
    { "Effect": "Allow", "Action": "rekognition:DetectModerationLabels", "Resource": "*" },
    { "Effect": "Allow", "Action": "cloudfront:CreateInvalidation", "Resource": "arn:aws:cloudfront::<ACCOUNT_ID>:distribution/<MEDIA_CDN_DISTRIBUTION_ID>" }
  ]
}
```

- `s3:ListBucket` makes a missing photo come back as "not found" rather than
  "access denied", which is what the code expects.
- Whatever the answer above, the **instance role** also needs
  `secretsmanager:GetSecretValue` on the secret from C6. Elastic Beanstalk reads
  that secret when it starts instances.

### C8. Environment settings (one `eb setenv`, before the deploy)

Today's code ignores every one of these, so set them first. The deploy then
starts the app and Sidekiq with everything already in place.

```bash
eb setenv -e Thinly-env CUSTOM_DOMAINS=off MEDIA_BUCKET=<bucket> MEDIA_CDN_HOST=media.thin.ly MEDIA_CDN_KEY_PAIR_ID=<K…> MEDIA_CDN_DISTRIBUTION_ID=<E…> STRIPE_PORTAL_CONFIGURATION=<bpc_…> STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET=<whsec_…> MAIL_POSTAL_ADDRESS="<street, city, state ZIP, country>"
```

**The private key**
- Elastic Beanstalk allows 4,096 bytes for **all** environment properties
  together, and the private key alone is about 1.7 KB. That's why it lives in
  Secrets Manager.
- `eb printenv Thinly-env | wc -c` shows roughly how much is used now.
- In the console, go to Configuration → Environment properties. Add
  `MEDIA_CDN_PRIVATE_KEY`, set its source to **Secrets Manager**, and give it
  the ARN of the secret from C6.

**Leave these unset for now**
- `SUPPORT_PAYMENTS_ENABLED` and `CREATOR_FEATURES` (phase G).
- `EXTENSION_STORE_URL`, until the extension is listed in the Chrome Web Store.
- The `CUSTOM_DOMAIN_*` values (G5).

**`MAIL_POSTAL_ADDRESS` before the first Monday.** It goes in the weekly email's
footer, which US law requires (see D4). Every other new setting has a sensible
default; the full list is in the [appendix](#appendix-settings-added-in-this-release).

### C9. Check the instances

Open a shell on an instance (`eb ssh Thinly-env`, or Session Manager):

```bash
magick -list format 2>/dev/null | grep -i -E 'webp|heic' || convert -list format | grep -i -E 'webp|heic'
```

- **WEBP must be listed:** every photo is stored as WebP.
- **HEIC is nice to have.** Without it, iPhone HEIC uploads get a clear error,
  and iPhones usually send JPEG on the web anyway.

**Migrations**
- `eb printenv Thinly-env | grep RAILS_SKIP_MIGRATIONS` should print nothing, or
  `false`.
- The last deploy's log should show the migrate step:
  `sudo grep -n 'db:migrate' /var/log/eb-engine.log | tail -3`.
- If you can't confirm both, run the migrations by hand right after the deploy
  (D3). The site may show errors in the minute between the two.

**Ruby**
- `eb status Thinly-env` should show the platform ending in
  `Ruby 4.0 running on 64bit Amazon Linux 2023/4.15.4`, or a newer version.
- In the [production console](#appendix-commands-on-production), `prod ruby -v`
  should print `ruby 4.0.10` or newer.

## D. Deploy

### D1. Snapshot the database

In RDS, open the database and choose Actions → Take snapshot, for example
`thinly-before-personal-pages`. Wait until it's Available.

### D2. Deploy

```bash
cd thin.ly && git switch develop && git pull && eb deploy Thinly-env
```

**What happens**
- The two new gems install: `aws-sdk-cloudfront` and `aws-sdk-rekognition`.
- The 42 migrations run.
- The app restarts, and the deploy hooks restart Sidekiq.
- Leftover untracked folders such as `games/` don't matter, because only the
  commit ships.

**The two slow spots**
- The first-week migration reads the whole `clicks` table.
- The `links` index builds (C2).

### D3. Confirm

In the [production console](#appendix-commands-on-production):

```bash
prod rails db:version
```

It should print `Current version: 20261128183001`. If the number is older, the
migrations didn't run: run `prod rails db:migrate` now.

```bash
prod rails runner 'puts Sidekiq::Cron::Job.all.map(&:name).sort'
```

The list should be: `custom_domains_check`, `governance`, `media_cleanup`,
`membership_fee_sync`, `payment_recovery_reminders`, `publish_due_posts`,
`social_counts` and `weekly_results`.

```bash
prod rails runner 'puts ENV["MEDIA_CDN_PRIVATE_KEY"].to_s.start_with?("-----BEGIN")'
```

This should print `true`. It reads the same settings file Sidekiq does.

Last, `systemctl is-active sidekiq` should say `active`, and
`/var/app/current/log/sidekiq.log` should show no errors.

### D4. What now goes out on its own

- **Mondays at 14:00 UTC:** "Your week on thin.ly" goes to every customer with
  something to report, except a 10% holdout.
  - The first one goes the Monday after the deploy.
  - Make sure your mail provider's daily limit covers about one email per active
    customer.
- **Daily at 15:00 UTC:** failed-payment reminders, on day 3 and day 7.
- **First-week emails** start with new sign-ups. Existing accounts were filled
  in by the migration, so nobody gets a "first click" email for an old link.
- **Every minute:** scheduled posts go up.
- **Every 5 minutes:** domain checks (nothing to check while domains are hidden).
- **Nightly:** photo cleanup, membership fees and the social counts.

## E. Right after the deploy (one time)

```bash
prod rails thinly:photos:backfill
```

This marks profile photos uploaded before 2026-11-28, so Home doesn't ask those
people for a photo again.

```bash
prod rails revenue:backfill FROM_STRIPE=1
```

This records what paying customers are worth per month, read from Stripe, so
MRR is right from day one.

**Team access**
- `prod rails runner 'User.find_by!(email: "<teammate>").update!(role: "sales")'`
- Give each teammate a page handle. It's their referral code
  (`/register?ref=<handle>`).

Never run the demo tasks (`thinly:demo:…`) or `thinly:dev:rebuild_uploads` in
production. They refuse anyway.

## F. Smoke test (about 15 minutes)

**Signed out (a private window)**
- `curl -s -o /dev/null -w '%{http_code}\n' https://thin.ly/up` prints `200`.
- `curl -s https://thin.ly/api/v1/campaign_catalog | head -c 300` returns JSON.
  It returned 404 before this release.
- These pages load in the new design: `/`, `/features`, `/plans`, `/about`,
  `/resources`, `/contact_us`, `/terms`, `/privacy_policy`, `/register` and
  `/login`.
- On `/plans`, switch to yearly. The cards say "$84 billed yearly", "$288
  billed yearly" and "$984 billed yearly".

**Signed in**
- Home shows the setup steps, and the menu starts with your page.
- `/@<handle>` edits in place, and Preview works.
- Make a short link, open it in the private window, and see the click counted.
- Settings → Billing → Update card opens Stripe's portal, and the portal has no
  cancel button. Cancel plan is thin.ly's own flow.

**Behind the scenes, for the next 30 minutes**
- No new errors in the app log or `sidekiq.log`.
- Sidekiq's retry set stays empty.
- Stripe → Webhooks shows 200s as events arrive.

## G. Switch the new parts on: your page first, then everyone

After every `eb setenv` below, restart Sidekiq
([appendix](#appendix-commands-on-production)).

### G1. Posts on your own page

```bash
prod rails "thinly:creator_pages:enable[sdemian,posts]"
```

- Post a photo. Rekognition checks it, then it appears.
- From a second account, like it, comment on it and follow you. The bell shows
  each one.

### G2. Tips

```bash
eb setenv -e Thinly-env SUPPORT_PAYMENTS_ENABLED=true
```

Then restart Sidekiq.

1. Go to Earnings → Connect Stripe and finish Stripe's onboarding.
2. On your page, open Support and choose "Show it on my page".
3. From the second account (an owner can't pay themself), pay the smallest
   amount. It appears in Earnings with its source.
4. Refund it in your Stripe dashboard. It drops out of the totals.

### G3. Memberships on your own page

```bash
prod rails "thinly:creator_pages:enable[sdemian,members]"
```

1. Create a tier and a members-only post.
2. Signed out, the post is locked.
3. Join from the second account. The post opens, and its photo address is
   signed (`?Expires=…&Signature=…`).
4. Cancel the membership and refund the payment.

### G4. Everyone

```bash
eb setenv -e Thinly-env CREATOR_FEATURES=posts,members
```

Then restart Sidekiq.
- Every page can now post and offer memberships.
- The public pages start talking about posts and memberships: they follow these
  switches.

### G5. Later

- **Own domains:** follow CUSTOM_DOMAINS.md → "Production runbook". None of it
  has run against AWS yet.
  - One correction to that runbook: if `AWS_ACCESS_KEY_ID` is an environment
    property (C7), the AWS SDK uses those keys and not the instance role.
  - In that case, attach `deploy/custom-domains/iam-policy.json` to that IAM
    user.
- **Browser extension:** publish it to the Chrome Web Store, then set
  `EXTENSION_STORE_URL` to its listing.
- **Before you announce photos widely:** add child-safety hash matching (Thorn
  Safer or PhotoDNA) and the NCMEC runbook (CREATOR_PAGES.md §9 and §11).

## H. If something goes wrong

**One part misbehaves:** switch it off and restart Sidekiq.
- `eb setenv -e Thinly-env SUPPORT_PAYMENTS_ENABLED=false`
- `CREATOR_FEATURES=` (an empty value removes it)
- `CUSTOM_DOMAINS=off`
- For a single creator:
  `prod rails "thinly:creator_pages:disable[<handle>,posts]"`

**Roll the code back**
1. `eb appversion` lists the versions. Deploy the one before:
   `eb deploy Thinly-env --version <label>`.
2. The database can stay as it is. The 42 migrations only add tables and
   columns, and the old code ignores them.
3. Remove the seven new scheduled jobs. The old code never deletes them, and
   they would fail every minute:

   ```bash
   prod rails runner '%w[weekly_results payment_recovery_reminders custom_domains_check media_cleanup publish_due_posts membership_fee_sync social_counts].each { |n| Sidekiq::Cron::Job.find(n)&.destroy }'
   ```

**Prices:** move the `_year` lookup keys back to the old prices only if the
rollback lasts. Until then, the old site says $90 and Stripe charges $84, which
favours customers.

**Restoring the snapshot is the last resort:** it loses everything written since
D1.

## I. The first week

**Daily**
- Elastic Beanstalk health and 5xx errors.
- Sidekiq's retries and dead jobs.
- Failed deliveries in Stripe → Webhooks.
- Bounces after Monday's email.

**After a week of real traffic**
- Team → Page speed, on phones.
- The Rekognition line on the AWS bill: about $1 per 1,000 photos.

---

## Appendix: commands on production

On an instance (`eb ssh Thinly-env`, or Session Manager), define this once per
shell. It loads the app's settings, the platform's Ruby and the production
bundle: the same setup as `.platform/files/start-sidekiq.sh` and
STRIPE_ORPHAN_CUSTOMER_CLEANUP.md.

```bash
prod() { sudo -u webapp bash -c 'set -a; . /opt/elasticbeanstalk/deployment/env; set +a; cd /var/app/current; export RAILS_ENV=production RACK_ENV=production BUNDLE_GEMFILE=/var/app/current/Gemfile BUNDLE_WITHOUT="development:test"; for f in /opt/elasticbeanstalk/bin/use-app-ruby.sh /opt/elasticbeanstalk/support/scripts/use-app-ruby.sh; do [ -f "$f" ] && . "$f" && break; done; bundle exec "$@"' prod "$@"; }
```

Then run, for example, `prod rails console`, `prod rails db:version` or
`prod rails runner '…'`. Don't run `bundle install` on an instance.

**Restart Sidekiq** after any `eb setenv`, on every instance:

```bash
sudo systemctl restart sidekiq
```

## Appendix: settings added in this release

| Setting | When | Value | What it does |
|---|---|---|---|
| `CUSTOM_DOMAINS` | Before the deploy | `off` | Hides own domains until the CloudFront side exists. **Domains are on when this is unset.** |
| `MEDIA_BUCKET` | Before the deploy | bucket name | Storage for photos. Without it, production refuses photo uploads. |
| `MEDIA_CDN_HOST` | Before the deploy | `media.thin.ly` | Where photos are served from. |
| `MEDIA_CDN_KEY_PAIR_ID` | Before the deploy | `K…` | Signs the addresses of members-only photos. |
| `MEDIA_CDN_PRIVATE_KEY` | Before the deploy, via Secrets Manager | the key on one line, `\n` between lines | Same. |
| `MEDIA_CDN_DISTRIBUTION_ID` | Before the deploy | `E…` | When a photo stops being public, clears its old addresses from the CDN. |
| `STRIPE_PORTAL_CONFIGURATION` | Before the deploy | `bpc_…` | Billing portal without Stripe's cancel button. |
| `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET` | Before the deploy | `whsec_…` | Until it's set, the Connect webhook answers 503. |
| `MAIL_POSTAL_ADDRESS` | Before the first Monday | postal address | The weekly email's footer. |
| `SUPPORT_PAYMENTS_ENABLED` | G2 | `true`, exactly | Tips and memberships. |
| `CREATOR_FEATURES` | G4 | `posts,members` | Posts (with follows, likes and comments) and memberships for every page. |
| `EXTENSION_STORE_URL` | When it's listed | an https store link | Offers the browser extension. |
| `CUSTOM_DOMAIN_DISTRIBUTION_ID`, `CUSTOM_DOMAIN_CONNECTION_GROUP_ID`, `CUSTOM_DOMAIN_TARGET`, `CUSTOM_DOMAIN_IPS` | G5 | from `edge:setup` | Own domains (CUSTOM_DOMAINS.md). |
| `MEDIA_REGION` | Only if the photo bucket isn't in the avatar bucket's region | region | Also Rekognition's region. |
| `MEDIA_MODERATION` | Leave unset | — | Unset means Rekognition checks every photo. `off` turns that off. |
| `SUPPORT_APP_HOST` | Leave unset | — | Where people land after Stripe. Defaults to `DEV_HOST`. |
| `SALES_GOAL_ARR`, `SALES_GOAL_DATE`, `EARNING_PAGES_GOAL` | Optional | defaults `1000000`, `2027-11-30`, `20000` | Goals shown in the sales cockpit. |
| `UPLOADS_STORAGE` | Never in production | — | Development only. |
| `ORIGIN`, `CONFIRM`, `FROM_STRIPE`, `AWS_PROFILE` | — | — | Arguments for one-off tasks, not app settings. |

**These must still be set, as before:**
- `REDIS_URL` and `DEV_HOST`;
- `ANTHROPIC_API_KEY`, or the credential;
- `STRIPE_SECRET_KEY` and the plan webhook's secret;
- the avatar bucket settings.

**More detail:**
- SUPPORT_SETUP.md: tips.
- CREATOR_PAGES.md: the "Before production" lists under each phase.
- RETENTION_AND_SALES.md: plans, the cockpit and emails.
- CAMPAIGNS_PLATFORM.md: campaigns, the API and MCP.
- CUSTOM_DOMAINS.md: own domains.
