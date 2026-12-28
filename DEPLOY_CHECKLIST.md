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
- It reads settings on startup. The configuration postdeploy hook restarts
  and verifies it after `eb setenv`. On older releases without that hook,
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
bundle exec rspec
```

```bash
bin/rubocop
```

```bash
bin/brakeman --no-pager
```

This is the command CI runs. Once A2 is done it should report 0 security
warnings and exit with 0.

Specs always use production's LevelCode hosts and no real Stripe keys
(`spec/support/levelcode_hosts.rb`, `spec/support/stripe_accounts.rb`), whatever
your shell or `config/application.yml` say.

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

### C1. Rehearse the money in a Stripe sandbox

The specs stub Stripe. Use isolated test data, test keys for **both**
accounts and separate sandbox webhook destinations. Never test by paying
yourself or entering real payment information in live mode.
[Stripe testing](https://docs.stripe.com/testing)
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

> **Not on today's account.** thin.ly is moving to a Stripe account of its own
> (section J), and LevelCode keeps today's. Creators' connected accounts and
> their members' subscriptions belong to the account they were made on and
> can't follow thin.ly, so do this step on thin.ly's new account, after J.

1. **Turn on Connect.** Use [Accounts v2](SUPPORT_SETUP.md#creator-onboarding),
   direct charges, full Stripe Dashboard, Stripe-hosted onboarding and Stripe
   fee and loss collection. Complete the platform profile and branding.
2. **Verify the J3 webhook** at `https://thin.ly/api/v1/webhooks/connect`. Do
   not create a duplicate. Set
   it to listen to **events on connected accounts** (not your own account).
   Keep **snapshot** delivery, not v2 thin events, for these 13 events:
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

**Thinly-env, us-east-1 (2026-12-22).** The private bucket
`thinly-creator-media-prod-e-kqxbqamttp` already exists. Do not reuse the
avatar bucket. Block Public Access, bucket-owner-enforced ownership, SSE-S3
and an HTTPS-only policy are in place. CORS allows `https://thin.ly` to PUT,
GET and HEAD with `Content-Type`, `If-None-Match` and `x-amz-*`. The production app can upload,
read signed URLs, copy and delete there. Unsigned reads are denied.

Apply the [shared S3 and CloudFront spending controls](deploy/creator-media/SPENDING.md)
before expanding access. The Rekognition counter is independent.
For the existing S3 setup, leave **all** `MEDIA_CDN_*` variables unset.
`MediaStorage::S3` signs both kinds of reads. The CDN steps below are for
a future migration, not required for this path. Don't apply the combined
settings in C8 to roll out media alone.

1. The Rails storage client and moderation client use different identities.
   The EC2 worker role needs [this one moderation permission](deploy/creator-media/rekognition-policy.json).
   An IAM administrator should check the role's other consumers before applying it:

   ```bash
   aws iam put-role-policy --role-name aws-elasticbeanstalk-ec2-role \
     --policy-name ThinlyCreatorMediaModerationUsEast1-e-kqxbqamttp \
     --policy-document file://deploy/creator-media/rekognition-policy.json
   ```

2. Before setting `MEDIA_BUCKET`, run the [moderation check](deploy/creator-media/check_moderation.rb)
   on each instance. It uses the same environment file and user as Sidekiq.
   Apply the `create_rekognition_usages` migration first. Keep intake off and
   drain older workers until every instance uses the same database, region
   (`us-east-1`) and `REKOGNITION_MONTHLY_BUDGET_USD` (default `1000`).
   For a mid-month rollout allow only the remaining whole dollars this month.
   The new counter starts at zero and cannot see earlier AWS charges.
   Each run of the moderation check spends one attempt.
   From the deployed repo root (or supply the check on standard input):

   ```bash
   sudo systemd-run --quiet --pipe --wait --collect -p User=webapp -p Group=webapp \
     -p WorkingDirectory=/var/app/current -p EnvironmentFile=/opt/elasticbeanstalk/deployment/env \
     -p 'Environment=RAILS_ENV=production RACK_ENV=production BUNDLE_GEMFILE=/var/app/current/Gemfile BUNDLE_WITHOUT=development:test HOME=/home/webapp' \
     /bin/bash -c 'for f in /opt/elasticbeanstalk/bin/use-app-ruby.sh /opt/elasticbeanstalk/support/scripts/use-app-ruby.sh; do [ -f "$f" ] && . "$f" && break; done; exec bundle exec rails runner -' \
     < deploy/creator-media/check_moderation.rb
   ```

   Stop on any failure. Complete [the creator safety runbook](deploy/creator-media/SAFETY.md).
   The browser PUT preflight with `If-None-Match` returned 200; test a signed
   write from staging before launch.
   Older builds accept uploads on bucket configuration alone. Deploy the
   migration, gated backend and workers first. Never mix old workers with this setup.
3. Once the gated build is deployed, stage storage with intake **closed**:

   ```bash
   eb setenv -e Thinly-env MEDIA_UPLOADS_ENABLED=false MEDIA_BUCKET="${MEDIA_BUCKET:?Set the creator bucket}" MEDIA_REGION=us-east-1 MEDIA_MODERATION=rekognition REKOGNITION_MONTHLY_BUDGET_USD="${REKOGNITION_MONTHLY_BUDGET_USD:-1000}"
   ```

   Restart Sidekiq on every instance. Check the runbook and
   [read-only preflight](deploy/creator-media/check_safety.rb) before authorizing
   any photo activation. For the [approved creator pilot](deploy/creator-media/SAFETY.md#phase-1-manual-pilot),
   use `manual_review` with individual grants. The [hybrid pilot](deploy/creator-media/SAFETY.md#phase-2-hybrid-pilot)
   requires Hive Combined, Rekognition and a separate `photo_auto_approval`
   grant for automatic release. The [founder pilot](deploy/creator-media/SAFETY.md#founder-pilot)
   restricts uploads to one designated administrator. Use `founder` for both
   checks or explicitly choose `founder_rekognition` for Rekognition alone
   without known-material matching. Both require the individual grants for auto-approval.
   For [all creators with Rekognition](deploy/creator-media/SAFETY.md#all-creators-with-rekognition),
   use `creators_rekognition` without per-creator grants or Hive. Require two
   independent responders with confirmed addresses. Migrate reports before
   deploying. Test conflict routing in both directions before launch.
   For [Creator Launch Mode](deploy/creator-media/SAFETY.md#creator-launch-mode),
   choose `creator_launch` instead: set both `CHILD_SAFETY_FOUNDER_ID` and
   `CHILD_SAFETY_ADMIN_IDS` to `1`. This account reviews flags but cannot
   upload post photos or covers. An independent inbox is optional. Without
   one, reports about account 1 stay open and hidden from that account, with
   no email even for urgent reports. Test confidentiality and the primary
   pager for other creators. Keep intake off until the runbook is approved.
   In staging verify a cover and post in G1, the
   locked and unlocked views of a members-only post, deletion, and `/up/jobs`.
   For signed S3 reads, expect `X-Amz-Signature` instead of a CloudFront
   signature. Check each creator flag independently before G4. Payments
   remain a separate rollout. Keep the bucket when rolling back flags.

#### Optional CloudFront deployment

See the [CloudFront Pro access guide](deploy/creator-media/CLOUDFRONT_ACCESS.md) for setup and runtime IAM policies.

Post photos and cover photos need storage of their own. Until `MEDIA_BUCKET` is
set, production refuses photo uploads with "Photos are being switched on…".

1. **Bucket.**
   - Make it private, with Block Public Access on.
   - Browsers upload straight into it, so it needs this CORS rule:

     ```json
     [{ "AllowedOrigins": ["https://thin.ly"], "AllowedMethods": ["PUT"], "AllowedHeaders": ["Content-Type", "If-None-Match", "x-amz-*"], "MaxAgeSeconds": 3000 }]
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

### C8. Other environment settings

Keep media configuration separate and follow C6. Do not set the bucket
on any release that predates the upload gate.

```bash
eb setenv -e Thinly-env CUSTOM_DOMAINS=off MAIL_POSTAL_ADDRESS="<street, city, state ZIP, country>"
```

**The private key (optional CDN only)**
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

It should be at least `20261222000005`. If the number is older, the
migrations didn't run: run `prod rails db:migrate` now.

```bash
prod rails runner 'puts Sidekiq::Cron::Job.all.map(&:name).sort'
```

The list should include: `custom_domains_check`, `governance`, `media_cleanup`, `media_safety_recovery`,
`membership_fee_sync`, `payment_recovery_reminders`, `publish_due_posts`,
`social_counts` and `weekly_results`.

```bash
prod rails runner 'puts ENV["MEDIA_CDN_PRIVATE_KEY"].to_s.start_with?("-----BEGIN")'
```

Only expect `true` for the optional CDN. With the current signed S3 setup
this should print `false`.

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

**Profile photo history** requires the `create_profile_photos` migration and
read/write/delete access to `media/private/` in the private `MEDIA_BUCKET`.
Leave `MEDIA_UPLOADS_ENABLED` off: history copies only the processed avatar on
replacement. A failed archive stops the replacement. The backfill above
cannot recover already deleted files. Check with a test creator: replace a
photo, verify both photos on the public page, then turn off **Show previous
profile photos** and verify a fresh visitor sees only the current photo.
Previously issued history URLs expire after 15 minutes.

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

After every `eb setenv` below, verify Sidekiq restarted
([appendix](#appendix-commands-on-production)).

### G1. Posts on your own page

```bash
prod rails "thinly:creator_pages:enable[sdemian,posts]"
```

- Start with a text post. Only test photos with all C6 safeguards in place.
- From a second account, like it, comment on it and follow you. The bell shows
  each one.

### G2. Tips

**Only after section J and C5 on thin.ly's own account.** Confirm the
[Stripe review](SUPPORT_SETUP.md#stripe-review) covers the planned activities,
including crowdfunding before offering IronVane funding. Rehearse G2 and G3
in a sandbox first. This switch is global: it also affects memberships, shop
checkout and other creators, not just IronVane.

Run `prod rails thinly:stripe:preflight` again on the deployed version.
Require split on, billing unfrozen, the expected two account IDs, no creator
blocker, and successful checks. Verify the two scopes and delivery in Workbench.

```bash
eb setenv -e Thinly-env SUPPORT_PAYMENTS_ENABLED=true
```

Then restart Sidekiq.

1. Go to Earnings → Connect Stripe and finish Stripe's onboarding.
2. On your page, open Support and choose "Show it on my page".
3. **Sandbox only:** From another test account, pay with a Stripe test card.
   Verify the source in Earnings and refund in the sandbox. Check the total.
4. In production, monitor the first genuine payment, its connected account,
   fee, attribution and webhook delivery. Never submit a live test payment.

### G3. Memberships on your own page

**Only after section J**, for the same reason as G2.

```bash
prod rails "thinly:creator_pages:enable[sdemian,members]"
```

1. Create a tier and a members-only post.
2. Signed out, the post is locked.
3. **Sandbox only:** Join from the second test account. The post opens, and its photo address is
   signed (`?Expires=…&Signature=…`).
4. **Sandbox only:** Cancel the membership and refund the test payment.

### G4. Everyone

Complete the [creator safety requirements](deploy/creator-media/SAFETY.md)
and separate G2/G3 payment checks first. This switch is not the photo gate.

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

## H. If something goes wrong

**One part misbehaves:** switch it off and restart Sidekiq.
- `MEDIA_UPLOADS_ENABLED=false` pauses photos; keep storage and safety recovery running.
- `eb setenv -e Thinly-env SUPPORT_PAYMENTS_ENABLED=false`
- `CREATOR_FEATURES=` (an empty value removes it)
- `CUSTOM_DOMAINS=off`
- For a single creator:
  `prod rails "thinly:creator_pages:disable[<handle>,posts]"`

**Roll the code back**
Do not roll back across the photo gate with the bucket configured or any
pending cases. Follow the safety runbook first.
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
- Compare the [AWS Rekognition bill](https://aws.amazon.com/rekognition/pricing/)
  with the attempt count in `check_safety.rb`. The shared counter allows
  1,000 attempts per budget dollar per UTC calendar month. A photo takes one
  attempt, a 90-second clip up to 45. Job retries consume new attempts.
  SDK retries are off. Timeouts and failures keep their reservations.
  At exhaustion, new uploads and imports pause. Unfinished media that cannot
  be fully checked fails privately and must be uploaded again. Already checked
  media remains reviewable. Raising the limit preserves this month's count.
  Check pricing before changing regions or rates, and reconcile usage before
  resuming workers after a database restore. This covers thin.ly moderation
  calls only. Keep billing alerts for other usage, taxes and rate changes.

## J. Move thin.ly to its own Stripe account

Decided on 2026-11-28: **LevelCode keeps today's Stripe account, and thin.ly
moves to a new one.** This ships as its own deploy after the release (branch
`feat/separate-accounts`). The same branch gives LevelCode's emails a sender
and a mail login of their own.

**What people notice afterwards**
- **thin.ly customers:**
  - Receipts, invoices, Checkout and the portal say thin.ly.
  - Each customer keeps their card, price and billing date, and nobody is
    charged twice.
- **LevelCode customers:** nothing changes in Stripe. Their emails come from
  notifications@levelcode.ai.
- **Each billing portal** shows only its own product.

**How the code behaves**
- **Until `STRIPE_SPLIT` is on**, everything behaves as it does today: one
  account, one key, one webhook.
- **After it:**
  - thin.ly's calls use `STRIPE_SECRET_KEY`. LevelCode's pass
    `LEVELCODE_STRIPE_SECRET_KEY` with each request (`StripeAccounts`).
  - `/api/v1/webhooks` runs thin.ly's handlers for events signed with thin.ly's
    secret. Events signed with LevelCode's secret go to LevelCode's handler
    only.
  - LevelCode also gets its own endpoint, `/api/levelcode/v1/stripe_webhooks`.
- **The app refuses to boot** with the split on if a key or secret is missing,
  or if both products share one.

Use a single operator. Record the two Stripe account IDs and the previous
environment configuration securely. Never put credentials in shell history,
CI logs, tickets or chat. Use private secret-backed EB settings for keys and
signing secrets. Keep `SUPPORT_PAYMENTS_ENABLED` off through J6.

Omit `APPLY` to preview; only `APPLY=1` writes. Do not persist it as an
environment setting. Never use a production database for rehearsal. A
nonzero status can mean partial progress: inspect before retrying. Billing
freeze is required for checkout closure, customer snapshot and applying
balance/subscription moves. It does **not** stop automatic Stripe renewals.

### J1. thin.ly's account (Stripe dashboard)

1. In the [Stripe Dashboard](https://dashboard.stripe.com), open the account
   menu and choose **New account**. Leave the existing account with LevelCode.
   Use the actual legal entity, reusing details only if they apply. Complete
   verification, activate charges and payouts, and [request Stripe review](SUPPORT_SETUP.md#stripe-review).
   [Multiple accounts](https://docs.stripe.com/get-started/account/multiple-accounts)
2. **Public details:** name "thin.ly", a statement descriptor such as `THIN.LY`,
   support email support@thin.ly, website https://thin.ly, and logo and colors.
3. **Customer emails:** copy today's settings. The plan-change code relies on
   Stripe's "authentication needed" email.
4. **Custom email domain:** thin.ly (Settings → Emails). Its DNS records go
   next to Mailgun's.
5. **Revenue recovery:** Smart Retries on, and "cancel the subscription" after
   the last retry.
6. **Connect:** choose the Accounts v2 merchant settings in C5, then set the
   platform name, icon and color to thin.ly's. Its webhook comes in J3.

### J2. LevelCode's mail (Mailgun and DNS)

1. In Mailgun, add the domain levelcode.ai.
2. On levelcode.ai's DNS, add:
   - the SPF TXT record (`v=spf1 include:mailgun.org ~all`);
   - the DKIM TXT record Mailgun shows;
   - MX `mxa.mailgun.org` and `mxb.mailgun.org`, so replies can arrive;
   - `_dmarc` TXT `v=DMARC1; p=none`, to start.
3. Add a route: support@levelcode.ai → your inbox.
4. Create an SMTP login for levelcode.ai.

### J3. Deploy the branch, then copy the catalog

1. Deploy a release containing `thinly:stripe:preflight` with the split off.
   Verify the staged keys in isolated sandboxes before touching live billing.
2. **LevelCode's mail:**

   Configure `LEVELCODE_SMTP_USER_NAME` and `LEVELCODE_SMTP_PASSWORD` privately.

   Then restart Sidekiq. Ask LevelCode for a sign-in code: it should come from
   notifications@levelcode.ai, signed by levelcode.ai.
3. **thin.ly's new key, for the tasks only:**

   Stage the new Stripe key as `THINLY_NEXT_STRIPE_SECRET_KEY` on Thinly-env.
   Do not change `STRIPE_SECRET_KEY` or `STRIPE_SPLIT` yet.

4. **Check both accounts:**

   ```bash
   prod rails thinly:stripe:check
   ```

   Match the LevelCode and "Next thin.ly" IDs against the Dashboard, not
   just their names. Both must say live mode in production. Stop on any
   mismatch. The creator blocker is expected until the split is finished.
5. **Copy products, prices, the cancel-offer coupon and the portal settings:**

   ```bash
   prod rails thinly:stripe:copy_catalog
   ```

   Read the dry run: thin.ly's plans, every price including the old $90, $290
   and $990 yearly ones, and nothing of LevelCode's. Copies of archived prices
   stay active, with no lookup key, so the move can put their customers on
   them; checkout never offers them, and J6 archives them. Then:

   ```bash
   prod rails thinly:stripe:copy_catalog APPLY=1
   ```

   Keep the `STRIPE_PORTAL_CONFIGURATION=bpc_…` it prints.
6. **thin.ly's two webhook endpoints**, pinned to the app's API version:

   ```bash
   prod rails thinly:stripe:create_endpoints
   prod rails thinly:stripe:create_endpoints APPLY=1
   ```

   Inspect the preview before applying. In [Workbench](https://dashboard.stripe.com/workbench/webhooks)
   verify **Your account** for `/api/v1/webhooks` and **Connected accounts**
   for `/api/v1/webhooks/connect`. Store their separate signing secrets from
   Workbench privately for J5. The command no longer prints them.
   Run `prod rails thinly:stripe:preflight` before proceeding. This checks
   destination prices, portal, webhook URLs, versions and events; it cannot
   prove signature delivery, business approval or the two scopes.
7. **Stripe's customer copy:**
   1. Reconcile the thin.ly customer list, subscriptions and credits against
      today's account. Use Stripe's customer copy for the approved thin.ly
      customers only. Exclude LevelCode-only customers. Resolve shared
      balances and any missing payment methods with Stripe before the move.
   2. Accept the copy in thin.ly's account.
   3. When it's done (usually a couple of hours), download the mapping file
      from Documents. Protect it in a private directory readable only by the
      operator and the app user. Substitute that path for the examples below.

### J4. Rehearse against production (dry runs)

```bash
prod rails thinly:stripe:split_customers
prod rails thinly:stripe:move_balances CARD_MAP=/tmp/card_map_1.csv
```

```bash
prod rails thinly:stripe:move_subscriptions CARD_MAP=/tmp/card_map_1.csv
```

Every movable thin.ly plan should say `planned`. Resolve all balance and
subscription errors or skips before the
cutover:
- **Overdue or unpaid:** retry the invoice or cancel it, in today's account.
- **Schedules, tax rates or pending updates:** decide by hand.
- **Discounts it can't carry exactly:** a one-time discount still to use, a
  discount on the plan item, or a limited-time one that no whole number of
  months reproduces from that day. A limited-time discount is carried only
  for the renewals it still covers, never one more. Rerun after the next
  invoice, or a few hours later, or move those by hand.

### J5. Cutover (a quiet hour, about 45 minutes)

Note the time in UTC when you start; reconcile asks for it.

1. **Freeze thin.ly's billing, and stop Sidekiq on every instance:**

   ```bash
   eb setenv -e Thinly-env THINLY_BILLING_FROZEN=true
   ```

   ```bash
   sudo systemctl stop sidekiq
   ```

   Checkout, plan changes, cancel offers and the portal now say "Billing is
   being updated".
2. **Close thin.ly's open checkouts.** A checkout opened before the freeze
   stays open for up to a day. Paid after the split, it would report to
   LevelCode's handler, which ignores thin.ly's plans: the customer would pay
   for a plan thin.ly never records. A dry run first:

   ```bash
   prod rails thinly:stripe:close_checkouts
   ```

   It lists thin.ly's open checkouts (LevelCode's stay open), and any
   completed checkout of the last three days that hasn't reached the app.
   Then:

   ```bash
   prod rails thinly:stripe:close_checkouts APPLY=1
   ```

   Run it until it reports nothing open and nothing waiting. If a completed
   checkout stays "not received yet", resend that event from today's account
   (Developers → Events) and run it again. Don't go on until it passes.
3. **Keep today's customers as LevelCode's:**

   ```bash
   prod rails thinly:stripe:split_customers APPLY=1
   ```

4. **Turn the split on.** Copy LevelCode's values from today's account in the
   dashboard: its secret key, and the signing secret of the endpoint that
   posts to `/api/v1/webhooks`.

   In **one** Thinly-env configuration update set `STRIPE_SPLIT=true`,
   `LEVELCODE_STRIPE_SECRET_KEY` and `LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET`
   to today's account values. Set `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SIGNING_SECRET`,
   `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET` and `STRIPE_PORTAL_CONFIGURATION`
   to the new account values and remove `THINLY_NEXT_STRIPE_SECRET_KEY`.
   Stay frozen. Wait for every instance to finish updating and verify Sidekiq
   is still stopped before continuing.

5. **Check the accounts:**

   ```bash
   prod rails thinly:stripe:preflight
   ```

   It must end with "OK: thin.ly and LevelCode bill through separate accounts."
   If the app won't boot, its log names the missing or shared setting.
6. **Check the routing:** use sandbox events for rehearsal; inspect genuine
   event deliveries in production. Expect `[Stripe Webhook]` for thin.ly and
   `[LevelCode Stripe]` for LevelCode. Keep the Connect secret separate.
7. **Second customer copy**, for anyone created since the first: select just
   those customers. Download its file too, for example `/tmp/card_map_2.csv`.
8. **Balances** (referral credits):

   ```bash
   prod rails thinly:stripe:move_balances CARD_MAP=/tmp/card_map_1.csv,/tmp/card_map_2.csv APPLY=1
   ```

9. **Subscriptions.** A dry run first, then in batches until nothing is left:

   ```bash
   prod rails thinly:stripe:move_subscriptions CARD_MAP=/tmp/card_map_1.csv,/tmp/card_map_2.csv
   ```

   ```bash
   prod rails thinly:stripe:move_subscriptions CARD_MAP=/tmp/card_map_1.csv,/tmp/card_map_2.csv APPLY=1 LIMIT=10
   ```

10. **Reconcile:**

    ```bash
    prod rails thinly:stripe:reconcile SINCE="2026-12-01 03:00 UTC"
    ```

    Nothing of thin.ly's may be left on today's account, and no revenue lines
    should have been written. If billing emails are waiting in the queue,
    remove the wrong ones before Sidekiq starts. It reads every queue the
    mailers use (here, `default`) and fails if it can't read them.
11. **Unfreeze billing, and start Sidekiq on every instance:**

    ```bash
    eb setenv -e Thinly-env THINLY_BILLING_FROZEN=
    ```

    ```bash
    sudo systemctl start sidekiq
    ```

### J6. After

1. **Check:**
   - Verify the deployed plan prices and webhooks with the read-only
     `prod rails thinly:stripe:preflight`. Purchase and refund tests belong
     in the sandbox (C1), not on live cards.
   - Settings → Billing → Update card: the portal says thin.ly and shows only
     thin.ly's plan.
   - LevelCode's own prices and Dashboard events stay in its account.
   - One email from each product: check the From and the "signed-by" domain.
2. **Move LevelCode's endpoint:** in today's account, change the URL of the
   endpoint that posts to `/api/v1/webhooks` to
   `https://levelcode.ai/api/levelcode/v1/stripe_webhooks`. It keeps its
   signing secret.
3. **Archive thin.ly's products** in today's account.
4. **Archive the old prices on thin.ly's account**, once reconcile reports
   nothing left on today's account (the task refuses until then):

   ```bash
   prod rails thinly:stripe:archive_old_prices
   ```

   ```bash
   prod rails thinly:stripe:archive_old_prices APPLY=1
   ```

   Customers on them keep renewing; nobody new can buy them.
5. **Tell whoever does the accounts:** on the move day, today's account shows
   one cancellation per moved plan, and thin.ly's shows one new subscription
   each.
6. **Then C5 on thin.ly's account, then G2 and G3.**

### J7. If something goes wrong

- **Before switching accounts:** leave the split off. Verify routing, resume
  workers and unfreeze when safe. Expired checkouts must be started again.
- **After switching:** keep billing frozen. Check both accounts for new
  customer IDs, balance entries and subscriptions, even after errors or
  timeouts. Only restore the entire previous configuration if no dependent
  writes occurred. Otherwise reconcile and fix forward; never simply flip
  back after a move. Check both sides of any partial credit transfer and any
  duplicate renewal risk before retrying. Restart workers only after J5.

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

**Restart Sidekiq** on every instance if the config hook isn't deployed:

```bash
sudo systemctl restart sidekiq
```

## Appendix: Development: two addresses

thin.ly and LevelCode each need their own tunnel. The app tells them apart only
by host, so when `thinly.ngrok.app` is also listed as a LevelCode host, every
thin.ly page and email link on it lands on LevelCode (`/links` became
`/ai/links`). Development now refuses to start until they differ
(`config/initializers/dev_hosts.rb`).

1. **Reserve a second ngrok domain** for LevelCode, for example
   `levelcode-dev.ngrok.app` (ngrok dashboard → Domains).
2. **Name both tunnels** in `~/Library/Application Support/ngrok/ngrok.yml`,
   keeping its authtoken:

   ```yaml
   version: "3"
   endpoints:
     - name: thinly
       url: https://thinly.ngrok.app
       upstream:
         url: 3000
     - name: levelcode
       url: https://levelcode-dev.ngrok.app
       upstream:
         url: 3000
   ```

   Then change `ngrok.sh` to `ngrok start thinly levelcode`.
3. **Remove the `LEVELCODE_HOSTS` and `LEVELCODE_ORIGIN` exports from
   `~/.zshrc`.** Exported values win over `config/application.yml`.
4. **Put LevelCode's settings in `config/application.yml`** under
   `development:`, so tests never see them:

   ```yaml
   development:
     LEVELCODE_HOSTS: "levelcode.ai,www.levelcode.ai,levelcode-dev.ngrok.app"
     LEVELCODE_ORIGIN: "https://levelcode-dev.ngrok.app"
   ```

5. **Register LevelCode's sign-in callback:** add
   `https://levelcode-dev.ngrok.app/ai/auth/callback` to the Google and GitHub
   OAuth apps.
6. **Restart from a fresh shell.** `Levelcode::Hosts` reads the environment
   once per process.

**Until the second domain exists**, keep LevelCode at `/ai` on thin.ly's
tunnel. Leave `thinly.ngrok.app` out of `LEVELCODE_HOSTS`, and set
`LEVELCODE_ORIGIN` to thin.ly's tunnel too. Left unset, it sends `/ai` to
levelcode.ai:

```yaml
development:
  LEVELCODE_HOSTS: "levelcode.ai,www.levelcode.ai"
  LEVELCODE_ORIGIN: "https://thinly.ngrok.app"
```

LevelCode's sign-in callback is then
`https://thinly.ngrok.app/ai/auth/callback`.

### Trying the Stripe split locally
- `STRIPE_SPLIT=true`.
- `STRIPE_SECRET_KEY`: thin.ly's new account's test key.
- `LEVELCODE_STRIPE_SECRET_KEY`: today's account's test key.
- Their webhook secrets, from two `stripe listen` forwarders.
- `bin/rails thinly:stripe:rehearsal_copy APPLY=1` creates test customers
  and a local mapping file in place of the customer copy. Use fresh sandbox
  data; don't repeat this step for the same customers.

## Appendix: settings added in this release

| Setting | When | Value | What it does |
|---|---|---|---|
| `CUSTOM_DOMAINS` | Before the deploy | `off` | Hides own domains until the CloudFront side exists. **Domains are on when this is unset.** |
| `MEDIA_BUCKET` | After gated deploy, C6 | bucket name | Storage, not permission to accept photos. |
| `MEDIA_UPLOADS_ENABLED` | After safety approval only | `true` | Master switch for post/cover intake. Requires [mode-specific safety settings](deploy/creator-media/SAFETY.md). |
| `CHILD_SAFETY_PROVIDER` | Before photo activation | `founder_rekognition`, `founder`, `manual_review`, `hybrid`, `creators_rekognition`, `creator_launch` or `hive_combined` | Select one explicit policy on every node. |
| `CHILD_SAFETY_FOUNDER_ID` | Founder pilots or Creator Launch | Numeric admin user ID | Sole uploader in founder pilots; excluded reviewer in Creator Launch. Verified account email is used if `CHILD_SAFETY_EMAIL` is unset. |
| `CHILD_SAFETY_ESCALATION_EMAIL` | Optional in Creator Launch | Independent monitored address | Receives ID-only alerts about the reviewer. No fallback to the reviewer or shared pager. |
| `MEDIA_CDN_HOST` | Before the deploy | `media.thin.ly` | Where photos are served from. |
| `MEDIA_CDN_KEY_PAIR_ID` | Before the deploy | `K…` | Signs the addresses of members-only photos. |
| `MEDIA_CDN_PRIVATE_KEY` | Before the deploy, via Secrets Manager | the key on one line, `\n` between lines | Same. |
| `MEDIA_CDN_DISTRIBUTION_ID` | Before the deploy | `E…` | When a photo stops being public, clears its old addresses from the CDN. |
| `STRIPE_PORTAL_CONFIGURATION` | J5 | `bpc_…` | Billing portal without Stripe's cancel button. |
| `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET` | J5 | `whsec_…` | Until it's set, the Connect webhook answers 503. |
| `MAIL_POSTAL_ADDRESS` | Before the first Monday | postal address | The weekly email's footer. |
| `SUPPORT_PAYMENTS_ENABLED` | G2 | `true`, exactly | Tips and memberships. |
| `CREATOR_FEATURES` | G4 | `posts,members` | Posts (with follows, likes and comments) and memberships for every page. |
| `EXTENSION_STORE_URL` | When it's listed | an https store link | Offers the browser extension. |
| `CUSTOM_DOMAIN_DISTRIBUTION_ID`, `CUSTOM_DOMAIN_CONNECTION_GROUP_ID`, `CUSTOM_DOMAIN_TARGET`, `CUSTOM_DOMAIN_IPS` | G5 | from `edge:setup` | Own domains (CUSTOM_DOMAINS.md). |
| `MEDIA_REGION` | Required for the pilot | `us-east-1` | Also Rekognition's region. |
| `MEDIA_MODERATION` | C6 | `rekognition` | Production rejects `off` and unknown values. |
| `REKOGNITION_MONTHLY_BUDGET_USD` | Before C6 checks | `1000` | Whole USD across workers. Defaults to 1,000. Zero, blank or invalid values block scans. |
| `SUPPORT_APP_HOST` | Leave unset | — | Where people land after Stripe. Defaults to `DEV_HOST`. |
| `SALES_GOAL_ARR`, `SALES_GOAL_DATE`, `EARNING_PAGES_GOAL` | Optional | defaults `1000000`, `2027-11-30`, `20000` | Goals shown in the sales cockpit. |
| `UPLOADS_STORAGE` | Never in production | — | Development only. |
| `ORIGIN`, `CONFIRM`, `FROM_STRIPE`, `AWS_PROFILE` | — | — | Arguments for one-off tasks, not app settings. |

**For the move to thin.ly's own Stripe account (section J):**

| Setting | When | Value | What it does |
|---|---|---|---|
| `LEVELCODE_SMTP_USER_NAME`, `LEVELCODE_SMTP_PASSWORD` | J3 | Mailgun login for levelcode.ai | LevelCode's emails go out from notifications@levelcode.ai through their own login. Until then they keep today's sender. |
| `LEVELCODE_MAIL_FROM`, `LEVELCODE_MAIL_REPLY_TO`, `LEVELCODE_SMTP_ADDRESS`, `LEVELCODE_SMTP_DOMAIN` | Optional | — | Override LevelCode's sender, its reply address (default support@levelcode.ai), and its SMTP host and domain (default smtp.mailgun.org, levelcode.ai). |
| `THINLY_NEXT_STRIPE_SECRET_KEY` | J3, removed at J5 | thin.ly's new key | Lets the tasks reach thin.ly's account before the split. The app ignores it. |
| `STRIPE_SPLIT` | J5 | `true` | thin.ly bills through its own account. The app won't boot if anything below is missing or shared. |
| `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SIGNING_SECRET`, `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET`, `STRIPE_PORTAL_CONFIGURATION` | J5 | thin.ly's new account's values | Before the split these fall back to the credentials. After it they must be set. |
| `LEVELCODE_STRIPE_SECRET_KEY`, `LEVELCODE_STRIPE_WEBHOOK_SIGNING_SECRET` | J5 | today's account's values | LevelCode's key and webhook secret. Without them it falls back to the credentials. |
| `THINLY_BILLING_FROZEN` | During J5 only | `true` | Pauses thin.ly's checkout, plan changes, cancel offers and portal. |
| `APPLY`, `CARD_MAP`, `LIMIT`, `SINCE`, `OUT`, `WEBHOOK_BASE_URL` | — | — | Arguments for the `thinly:stripe:*` tasks. |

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
