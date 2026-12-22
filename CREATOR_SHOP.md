# Creator shop and exclusives

## Before enabling checkout

1. Run `bin/rails db:migrate` for the target Rails environment. Deploy the web
   app and workers with the new order models and mailer. Use a test environment
   first. Check that mail delivery and the job queue work.
2. Follow [Support setup](SUPPORT_SETUP.md) for Stripe Connect, the connected
   account webhook (including async, expired and refund events), signing secret
   and `SUPPORT_APP_HOST`. Verify the return URL opens the React app. Set
   `SUPPORT_PAYMENTS_ENABLED=true` only when ready. This is shared with tips:
   a creator does not have to turn on the tip card to sell.
3. Use a private `MEDIA_BUCKET` in production. Never expose `media/private/`
   through a public bucket, CDN or static file route. Covers are public uploads;
   purchased files are not. Allow multipart requests large enough for a
   20,000,000-byte file plus headers. Test a backup and restore before launch:
   existing orders can reference old revisions of an edited listing.
4. Use a public creator profile with a ready Stripe account. Open **Shop** on
   the creator's own profile. Save a download or a commission as a draft,
   review the price, description and file or turnaround time, then publish.
   A shop with no published listings is hidden from visitors.
5. For **Exclusives**, enable both `posts` and `members` for the creator
   (or `CREATOR_FEATURES=posts,members` globally), configure membership tiers
   and publish a members-only post. Access follows the post's membership
   rules, not a thin.ly subscription or a one-time shop purchase.

## Guest downloads

Migration `20261222000004` adds guest checkout for digital downloads, using
the same payment switch and private storage as account purchases. Commissions
and memberships require an account. A guest purchase never registers an
account or automatically appears in an existing user's library.

- Set `DEV_HOST` to the HTTPS origin serving Rails in production. Route
  GET and POST `/shop/download` and POST `/shop/download/resend` to Rails
  without caching, URL rewrites, or injected scripts. Use the same Rails
  signing configuration on workers and web servers. Verify the queue,
  outbound mail and Redis rate limits before taking payments.
- Stripe Checkout collects the email. After the server verifies payment,
  the receipt goes to that address. Neither the Stripe return URL nor the
  order number can download the file. Check the Connect webhook logs and
  retry delivery if a paid session was missing its checkout email.
- The emailed link grants anyone holding it access to the purchased file
  for 48 hours. Keep click tracking and link rewriting off for receipts.
  Opening the link loads a standalone page; pressing **Download file**
  submits the signed token in a POST body. Full refunds revoke access
  immediately. Do not log request bodies, raw email contents or tokens.
- A guest can request another link with the order number and checkout
  email. Recovery sends to the stored address only, up to three times per
  hour per order. Reissuing a link does not extend the original link.
  Guest retry protection applies within the same browser tab; it is not
  a guarantee against repeat purchases across devices.

## Product links and attribution

Every listing gets a permanent thin.ly link. Migration `20261222000003`
creates a link for each existing listing and fills in historical sources
where the original click is still available. The default link is included;
each additional channel counts as one link against the creator's plan.
Reusing a channel on the same product does not create a second link.

- **Shop > Share**: use **New channel** for each placement, for example
  "Instagram bio", "Newsletter" and "Studio poster". Copy that channel's
  link or download its printable SVG. Every QR encodes the channel URL
  with `?r=qr`. A scan is a visit through that marked URL, not a count
  of physical camera scans. Copying a marked URL preserves that marker.
- Product links always point at the current handle. They stop resolving
  when paused, expired, unsafe, unlisted or when the shop goes offline.
  Inactive links retain their history. The default URL shared from the
  public product drawer is counted under **Product link**.
- **Shop > Insights**: compare all items or one product in a single
  currency over 7 days, 30 days or all time. The same channel name across
  products is grouped case-insensitively. Clicks and scans are separate
  non-bot visits, not unique people. Revenue per 100 visits uses total
  channel revenue divided by clicks plus scans in the selected period,
  multiplied by 100. Visits are dated by click time, sales by payment time.
- Checkout uses the tracked arrival available when the order is created.
  An existing open checkout retains that attribution. Only recorded human
  clicks owned by the seller qualify, and product links match only that
  product. If a click is still queued when payment arrives, Sidekiq retries
  matching it. Other creator links can receive sales credit but do not
  contribute product visits. Missing matches appear as **Unattributed**.
  These are link-based measurements, not proof of which app a buyer used:
  reusing one URL across platforms cannot distinguish them.
- Revenue is paid order value less refunds, before fees and taxes. A full
  refund removes the sale from totals. **Shop > Orders** shows the source
  on the seller's copy of each attributed order.

## Deleting a creator account

Deleting a creator account deletes its listings, orders and private files,
as it already deletes tips and memberships. Buyers lose access to that
creator's downloads. The payments stay in the creator's Stripe account.

## Test-mode acceptance checks

- Signed out, choose **Buy as guest** and use a test inbox. Check the paid
  confirmation, HTML and text receipts, and download on a separate device.
  Repeat with a delayed payment: no file should arrive before settlement.
  Request a fresh link, then refund in full and check both links are denied.
- From a second account, open `/@handle?item=ID#shop`. Buyers sign in to
  keep their purchases. Cancel once, then pay in test mode. Confirm one order,
  one receipt, and access in **Purchases**. Retry the webhook and refresh the
  return page: neither should create a second order or duplicate email.
- Replace a download and unpublish it. The original buyer should still get
  the original file; another account should not. Allowed files: PDF, JPG,
  PNG, ZIP, MP3 and WAV. Type checks are not malware scanning.
- Buy a commission with a brief. In **Shop** open **Sales**, start the order,
  then deliver the file. Check the customer's status, due date and delivery
  email. No download should be available before delivery.
- Make a channel under Share. Test its link and QR in separate browser
  sessions and confirm each opens the product. Check that
  a non-bot arrival with a recorded `tly_cid` produces a `download_sale` or
  `commission` conversion after payment. Direct item URLs don't by themselves
  generate click IDs. Orders without a matching click still appear in Sales.
- Partially refund the charge in Stripe: the attributed amount decreases.
  Fully refund it: the conversion disappears and further downloads stop.
  Refunds cannot retract files already downloaded. Shop sales do not count
  towards tip goals.
- Compare the same exclusive as a visitor, a member of the wrong tier and
  an eligible member. Check the response body as well as the visible UI.

Before a broad rollout, decide how to handle sales tax, disputes, commission
cancellations and file safety. This release does not automate those decisions.

## Next experiments, in priority order

These are proposals, not shipped features. The references are the creator
comparison PDFs supplied with the project, used as prompts rather than as
evidence of current competitor pricing or capabilities.

| Priority | Experiment | What to measure | Inspiration |
| --- | --- | --- | --- |
| 1 | Test a weekly comparison of a creator's top channels, highlighting changes in refund-adjusted revenue per 100 visits where traffic is sufficient. | Creators sharing twice; paid orders per channel | Gumroad p. 1; Ko-fi comparison p. 1 |
| 2 | Offer an optional way to claim a guest purchase after verifying ownership of the checkout address. | Checkout completion, library claims and recovery requests | Ko-fi comparison p. 1; Teachable pp. 3-7 |
| 3 | Pair an exclusive preview with an opt-in release list. Writers can send a drop to subscribers, export consented contacts and see which preview led to a membership. Never infer consent from payment. | Preview-to-member conversion and unsubscribes | Ghost, Memberful and Patreon p. 1; Teachable pp. 3-7 |
| 4 | Offer a starter bundle: a free sample, a paid resource and a short sequence of member lessons, all behind one stable link. Show an estimated proceeds breakdown before publishing. | Time to first sale and repeat buyers | Podia p. 1; Teachable pp. 1-7 |
| 5 | Turn a finished funding goal into an ongoing studio page. Reopen commission slots in batches, publish milestones and offer a stream alert only with explicit supporter opt-in. Never include a private brief. | Returning supporters and on-time deliveries | Kickstarter p. 1; Teachable pp. 3-7 |
