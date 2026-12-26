# thin.ly Support — setup

One-time support ("buy me a coffee") on a creator's `thin.ly/@handle` page, paid
straight into the creator's own Stripe account, with every payment attributed to
the link, channel or campaign that brought the supporter.

Creator checkout is **off by default**. Switching it off blocks new checkout
and onboarding, not existing renewals, hosted sessions or webhook processing.

## Stripe review

Keep LevelCode on the original account. Create a separate **thin.ly platform**
account from the [Dashboard](https://dashboard.stripe.com) account menu →
**New account**. This is different from the creator account that would receive
IronVane payments. Complete activation using the correct operating entity.
Ask [Stripe Support](https://support.stripe.com/contact) to confirm the
[restricted business](https://stripe.com/legal/restricted-businesses) scope
before enabling payments. Account activation alone is not a review of each use.

Draft for the operator to review and send (confirm the model and disclose
the actual project owner, relationship to thin.ly and countries of operation):

> Subject: thin.ly Connect platform and IronVane multiplayer crowdfunding review
>
> We run https://thin.ly, a creator profile platform with paid software
> subscriptions. We plan to use Stripe Connect Standard accounts and direct
> charges for one-time creator support, recurring memberships and digital
> goods, with a 0-5% platform fee depending on the creator's plan.
>
> We also want to crowdfund development of network multiplayer for the
> IronVane game on a thin.ly creator page. The proposed implementation takes
> payments immediately and displays progress toward a goal, even if that goal
> is never reached. It does not implement escrow, conditional collection,
> investment returns or reward fulfillment.
>
> Can you confirm which of these activities you approve for this account,
> including the appropriate recipient account for IronVane? What additional
> information, policies, safeguards or onboarding steps do you need before
> we process live payments? Can the SaaS billing move proceed separately?

Record Stripe's answer outside the repository. Do not relabel crowdfunding as
tips to avoid review. For rewards, preorders or all-or-nothing collection,
revise the request and the implementation before launch.

## IronVane rehearsal

1. In an isolated sandbox, use a test creator, not the platform or LevelCode
   as the recipient. Follow the test steps below. Check the intended creator,
   currency, charges and payout status in Stripe.
2. Set the headline to **Help build IronVane multiplayer** and goal title to
   **Network multiplayer: first playable online match**. Set a budget-backed
   target before publishing. The goal is a progress counter, not a payout
   threshold. Editing the title or amount starts the counter over.
3. For immediate support without rewards, proposed page text:
   “Help fund networking, server hosting and playtesting for IronVane. Your
   payment is collected now, even if we miss the goal. It is not a game
   purchase or a promise of early access.” Include the refund policy and
   contact information. Keep the page disabled until approved.
4. Create separate tracked links per channel in a Supporters campaign.
   Verify the paid contribution counts once after browser return and webhook
   redelivery, and drops out after a full refund. The goal counts paid
   one-time support since it started, before fees, not memberships or shop
   sales. Keep thin.ly promotion separate from IronVane funding: use a
   separate campaign and destination for thin.ly signups.

## How the money moves

- **Stripe Connect, Standard accounts, direct charges.** Each creator connects
  their own Stripe account. A supporter's payment is a Checkout Session created
  *on the creator's account*: the creator is the merchant, owns the balance, the
  payouts, the refunds and the disputes, and pays Stripe's processing fee.
- **thin.ly never holds a creator's money.** Its only revenue is the
  `application_fee_amount` on each payment.
- **The fee falls as the creator's plan grows** (`PlanEntitlements`):

  | Plan       | thin.ly fee |
  |------------|-------------|
  | Free       | 5%          |
  | Creator    | 3%          |
  | Influencer | 2%          |
  | Business   | 0%          |

  The fee is fixed on the `supports` row when the checkout is created, so a later
  plan change never rewrites what a past payment was charged. On the 0% plan no
  application fee is sent to Stripe at all.
- A payment is marked **paid only on what Stripe reports** — either when the
  supporter's browser comes back and the server retrieves the session from the
  creator's account, or when the Connect webhook delivers it. Both go through
  `Support#mark_paid!`, which is idempotent; arriving twice counts once.

## Before you switch it on

In production complete [the billing migration](DEPLOY_CHECKLIST.md#j1-thinlys-account-stripe-dashboard)
first. Run `prod rails thinly:stripe:preflight` after setup and again after
cutover. Match both account IDs, verify signed event delivery and confirm
the switch is appropriate **for all creators**, not only the game.

1. **Enable Connect** on the platform Stripe account (Dashboard → Connect → Get
   started) and choose **Standard** accounts. Fill in the platform profile and
   branding — Stripe will not create connected accounts until that is done.
2. **Check the Connect webhook endpoint** created in J3. Don't duplicate it.
   - URL: `https://thin.ly/api/v1/webhooks/connect`
   - Listen to: **Events on Connected accounts** (not "your account")
   - Events: the complete `StripeSplit::CONNECT_EVENTS` list in
     [stripe_split.rb](app/services/stripe_split.rb), including memberships
     and refunds. Test events sent to a production Connect URL are ignored.
     [Stripe Connect webhooks](https://docs.stripe.com/connect/webhooks?accounts-namespace=v1)

   This is a **separate endpoint with its own signing secret**. The existing
   `/api/v1/webhooks` endpoint (thin.ly's own subscriptions) is untouched and
   must stay as it is.
3. **Set the environment** (Elastic Beanstalk / `config/application.yml`):

   ```yaml
   STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET: whsec_…   # from the endpoint in step 2
   SUPPORT_PAYMENTS_ENABLED: "true"                 # the switch — do this last
   # Optional. Where supporters and creators land after Stripe. Defaults to DEV_HOST.
   # SUPPORT_APP_HOST: https://thin.ly
   ```

   Until `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET` is set the webhook answers 503
   and trusts nothing. Until `SUPPORT_PAYMENTS_ENABLED` is exactly `"true"` the
   connect and checkout endpoints answer 503 and the public profile returns
   `"support": null`.
4. Run the migrations (`bin/rails db:migrate`): `creator_accounts`,
   `support_pages`, `supports`.

## Try it end to end in Stripe TEST mode

Use test keys throughout (`STRIPE_SECRET_KEY=sk_test_…`) — no real money moves.

1. Forward Connect events to your machine:

   ```bash
   stripe listen --forward-connect-to localhost:3000/api/v1/webhooks/connect
   ```

   Put the `whsec_…` it prints in `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET`, set
   `SUPPORT_PAYMENTS_ENABLED=true`, restart Rails.
2. Sign in as a creator and open **Earnings** (`/earnings`). **Connect Stripe**
   calls `POST /api/v1/support/connect` and sends you to Stripe's onboarding; in
   test mode you can use Stripe's test data to complete it. You come back to
   `/earnings?connect=done`, which calls `POST /api/v1/support/connect/refresh`.
3. Switch the card on from your page: open `/@yourhandle` signed in, and in the
   Support spot press **Show it on my page** (or **Edit card**, then "Show the
   Support card on my page"). It sends `PATCH /api/v1/support` with
   `{ "page": { "enabled": true } }`, which is refused until Stripe reports
   `charges_enabled` and `details_submitted`.
4. Open `/@yourhandle` **signed out** (or in a private window: the page's owner
   can't pay on their own card), choose an amount and pay with the test card
   `4242 4242 4242 4242`. You return to `/@yourhandle?support=success&session_id=…`
   and the page calls `GET /api/v1/profiles/:handle/support/confirm`.
5. To see attribution: create a short link whose destination is your
   `/@yourhandle` URL, click it (the redirect appends `?tly_cid=…`), then pay.
   The support appears under that link in **Earnings → Sources**, and as a
   conversion with a value in the link's campaign report.
6. Refund the payment from the connected account's Stripe dashboard: the support
   becomes `refunded` and drops out of the totals.

## API at a glance

Creator (signed in, or API key):

| Method | Path | |
|---|---|---|
| GET | `/api/v1/support` | settings, account status, fee, earnings, sources |
| PATCH | `/api/v1/support` | edit the page (`{ "page": { … } }`) |
| POST | `/api/v1/support/connect` | Stripe onboarding link |
| POST | `/api/v1/support/connect/refresh` | re-read the account from Stripe |
| GET | `/api/v1/support/supporters?page=N` | paid and refunded support, newest first |
| PATCH | `/api/v1/support/supporters/:id` | `reply`, `hidden` |

Public:

| Method | Path | |
|---|---|---|
| GET | `/api/v1/profiles/:handle` | now carries a `support` block, or `null` |
| POST | `/api/v1/profiles/:handle/support` | start a payment → `{ "url" }` |
| GET | `/api/v1/profiles/:handle/support/confirm?session_id=…` | status after Stripe |
| GET | `/api/v1/profiles/:handle/support/supporters?sort=newest\|top&page=N` | the supporters wall, 10 at a time |
| POST | `/api/v1/webhooks/connect` | Stripe → thin.ly |

MCP: `get_support_summary` (read-only) returns the totals and the sources. The
totals are one-time support; members' money comes as figures of its own
(`earnings.members`). Sources count both: a member is one supporter, at what
they have paid and kept so far, in the same row as a support that came the
same way (`members` says how many of a row's supporters are members).

## Things worth knowing

- **Refunds are the creator's.** They refund from their own Stripe dashboard. A
  full refund withdraws the support and its conversion; a partial refund leaves
  it paid at the amount kept. Stripe does **not** return thin.ly's application
  fee on a refund unless the refund is created with `refund_application_fee`.
- **Currency.** A page prices in one of USD, EUR, GBP, CAD, AUD. The first time
  Stripe reports the connected account's currency, an untouched page adopts it.
  The currency cannot change once support has been received.
- **Limits.** One support is between 1.00 and 2,000.00 in the page's currency; a
  unit costs between 1.00 and 500.00.
- **No new tracking.** Attribution uses the first-party `tly_cid` click id already
  used for campaign conversions; no third-party cookies are involved.
- **Abandoned checkouts** stay `pending` until Stripe expires the session (24
  hours) and the `checkout.session.expired` event marks them `failed`. They never
  appear as supporters.
- **The supporters wall** on the public page is laid out like YouTube comments:
  a count with "Sort by" (newest, or biggest support first), each supporter with
  what they gave and what they wrote, and the creator's reply threaded under it.
  The first 10 come with the profile; the rest load from the endpoint above.
  Entries carry an opaque `key`, never the support id. A private supporter is
  "Someone" with no message and no reply on every page and in every order; a
  hidden one is left out entirely. There are no likes: visitors are not signed
  in, so a count could be inflated by anyone.

## Other creator features

Digital downloads and prepaid commissions reuse the Connect setup above. See
[Creator shop](CREATOR_SHOP.md) for private storage, test purchases, exclusive
posts and the rollout checklist. Shop sales are orders, not tips: they do not
appear on the supporters wall or increase the support goal.

Membership tiers and posts are separate [creator features](CREATOR_PAGES.md).
Shop receipts do not enroll buyers in newsletters or grant a membership.
Tickets, member-only pricing, coupons, gifts, wishlists and embeddable shop
widgets are not included.
