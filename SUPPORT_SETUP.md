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
> subscriptions. We plan to use Stripe Connect Accounts v2 and direct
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

### Offline Rails check

```bash
bundle exec rspec spec/requests/api/v1/ironvane_connect_spec.rb
```

This creates a temporary `@ironcave` and fan in the local **test** database.
Rails handles profile requests and verifies locally signed Connect events.
The Stripe SDK builds the requests, but its HTTP transport returns fixtures.
No sandbox key, actual charge, Stripe-hosted checkout, webhook delivery or
bank statement is involved. The profile and payments roll back after each test.

The check covers a $10 contribution with a $0.50 fee, partial and full
refunds, a $10 monthly membership with a 5% fee, renewal failure and recovery,
cancellation, replay and out-of-order events. The public goal must count
only the amount retained from one-time support, before fees.

### Stripe sandbox checks

1. Open the **thin.ly Connect platform sandbox**, not LevelCode or the
   creator's own Dashboard. In **Connected accounts**, select the existing
   IronVane test creator. In Workbench, retrieve that same account using
   `GET /v2/core/accounts/{id}` with `configuration.merchant`, `requirements`,
   `identity` and `defaults` included. Check test mode, full Dashboard, Stripe
   fee and loss collection, currency, card and payout status. Complete outstanding
   onboarding using test data only. Do not share single-use onboarding links.
   Dashboard checks alone don't exercise Rails or webhook delivery.
   For the customer-facing descriptor, the **IronVane account owner** should
   check the connected account's own sandbox Dashboard, Business settings,
   [statement descriptors](https://docs.stripe.com/get-started/account/statement-descriptors).
   Check that the test business name reflects IronVane, then set the full
   and shortened descriptors to `IRONVANE`. Verify both on the merchant and
   check `calculated_statement_descriptor` on a new test card charge.
   Do not change the platform descriptor or the bank payout descriptor.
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

- **Stripe Connect Accounts v2, direct charges.** Each creator connects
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

## Creator onboarding

Only the creator account and hosted link requests use the dedicated
[Accounts v2 client](app/services/support_payments/connect_accounts.rb).
The platform creates a merchant with a full Stripe Dashboard. Stripe collects
requirements and processing fees and covers negative balances. The creator
chooses their country during [hosted onboarding](https://docs.stripe.com/connect/hosted-onboarding?accounts-namespace=v2).
Reopening onboarding creates a new link, not a new merchant. Existing
`acct_` IDs on this platform work with v2; they do not move between platforms.
There is no fallback to creating a v1 account or using LevelCode's credentials.

The return URL is not proof of readiness. A server refresh checks the applied
merchant, active card payments and outstanding requirements. The existing
`details_submitted` field represents no current or overdue onboarding information
needed; `payouts_enabled` is tracked separately. No identity documents are stored.
Plan customers, Checkout, memberships, the LevelCode API version and webhook
secrets are not migrated by this integration.

## Before you switch it on

In production complete [the billing migration](DEPLOY_CHECKLIST.md#j1-thinlys-account-stripe-dashboard)
first. Run `prod rails thinly:stripe:preflight` after setup and again after
cutover. Match both account IDs, verify signed event delivery and confirm
the switch is appropriate **for all creators**, not only the game.

1. **Enable Connect** on the platform Stripe account (Dashboard → Connect → Get
   started). Choose direct charges, full Dashboard, Stripe-hosted onboarding,
   and Stripe fee and loss collection. Complete the platform profile and
   branding. You do not need to enable v1 account creation.
2. **Check the Connect webhook endpoint** created in J3. Don't duplicate it.
   - URL: `https://thin.ly/api/v1/webhooks/connect`
   - Listen to: **Events on Connected accounts**, **snapshot** format.
     [v2 merchants also emit v1 account.updated snapshots](https://docs.stripe.com/connect/accounts-v2/migrate-integration#webhook-events).
     Don't route v2 thin events to this endpoint.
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
   `"support": null`. Turning the switch off or setting
   `THINLY_BILLING_FROZEN=true` pauses new checkouts, not existing subscriptions.
   Keep the split credentials, Connect webhook and Sidekiq running so refunds
   and membership renewals can still be verified and recorded.
4. Run the migrations (`bin/rails db:migrate`): `creator_accounts`,
   `support_pages`, `supports`.

## Try it end to end in Stripe TEST mode

For a Rails rehearsal use an isolated test database and the
[local split settings](DEPLOY_CHECKLIST.md#trying-the-stripe-split-locally)
with `STRIPE_SPLIT=true`, distinct test keys and signing secrets. Set
`STRIPE_SECRET_KEY` to the thin.ly platform sandbox key, not the creator's.
Keep credentials outside Git. A creator made directly in Stripe is not
automatically associated with a Rails user: verify the test user's stored
`creator_account.stripe_account_id` matches before resuming. Never attach
accounts by matching emails or accepting a browser-supplied ID.

1. Use the Stripe CLI signed in to the **thin.ly platform sandbox** only.
   [Forward connected-account snapshots](https://docs.stripe.com/connect/webhooks?accounts-namespace=v2)
   to your machine:

   ```bash
   stripe listen --all-snapshot --forward-connect-to localhost:3000/api/v1/webhooks/connect
   ```

   Put the `whsec_…` it prints in `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET`, set
   `SUPPORT_PAYMENTS_ENABLED=true`, restart Rails and Sidekiq with the same
   isolated database and settings. Local checkout requires distinct test
   keys, a separate Connect secret, and the split enabled and unfrozen.
   Check the account IDs with `bin/rails thinly:stripe:check` before checkout.
2. Sign in as a creator and open **Earnings** (`/earnings`). **Connect Stripe**
   calls `POST /api/v1/support/connect` and sends you to Stripe's onboarding; in
   test mode you can use Stripe's test data to complete it. You come back to
   `/earnings?connect=done`, which calls `POST /api/v1/support/connect/refresh`.
3. Switch the card on from your page: open `/@yourhandle` signed in, and in the
   Support spot press **Show it on my page** (or **Edit card**, then "Show the
   Support card on my page"). It sends `PATCH /api/v1/support` with
   `{ "page": { "enabled": true } }`, which is refused until Stripe reports
   a ready account as described above.
4. Open `/@yourhandle` **signed out** (or in a private window: the page's owner
   can't pay on their own card), choose an amount and pay with the test card
   `4242 4242 4242 4242`. You return to `/@yourhandle?support=success&session_id=…`
   and the page calls `GET /api/v1/profiles/:handle/support/confirm`.
5. To see attribution: create a short link whose destination is your
   `/@yourhandle` URL, click it (the redirect appends `?tly_cid=…`), then pay.
   The support appears under that link in **Earnings → Sources**, and as a
   conversion with a value in the link's campaign report.
6. Refund the payment from the connected account's Stripe dashboard: the support
   becomes `refunded` and drops out of the totals. Verify the application fee
   refund separately in the platform sandbox, not just the goal balance.
7. With memberships enabled, join `/@ironcave` as a different test fan for
   $10/month. Verify the first payment, a renewal, and a refunded invoice
   in the creator's Members totals. For invoices without a fee field, the
   default queue reconciles the single card charge and any early refunds.
   Check that the one-time goal is unchanged. Cancel the test subscription
   and check that member access ends when Stripe reports cancellation.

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
