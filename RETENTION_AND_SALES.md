# thin.ly — retention and the sales cockpit

Seven features that keep paying customers and help a small sales team find the
next ones. Each one writes what it did to the revenue ledger (`account_events`),
so the sales cockpit at `/sales` shows whether it is working — no feature here
is assumed to pay off without a number to check it against.

| # | Feature | Where | What it measures in the cockpit |
|---|---------|-------|---------------------------------|
| 1 | Sales cockpit | `/sales` (roles `sales`, `admin`) | MRR, the pace to the goal, pages that earn, movements, customers to save, leads, who uses landing pages, who brought in whom |
| 2 | Failed-payment recovery | banner + Billing page + 3 emails | failed cards fixed ÷ failed (industry median ≈ 13%) |
| 3 | Cancel flow with offers | Billing → Cancel plan | stayed ÷ decided (good flows keep 15–30%), top reasons |
| 4 | Weekly results email | Mondays, with a 10% holdout | cancellations: gets it vs held out, with a p-value |
| 5 | First week | Home guide, welcome + first-click emails, password reset | the new-account funnel: signed up → link → click → paying |
| 6 | Upgrade moments, yearly, honest pricing | limit window, Billing, `/plans` | expansion and yearly share in MRR |
| 7 | Referrals ("Give $10, get $10") | Billing card, page footers | signups, paying, credits given |

## Switching it on in production

1. **Migrations.** Five new ones (`account_events`, subscription revenue
   columns, payment recovery, pause, user first-week and email preferences).
   The first-week migration backfills `first_click_at` from existing clicks so
   nobody gets a "first click" email for an old link.
2. **Backfill what customers already pay** so MRR is right from day one:
   `FROM_STRIPE=1 bin/rails revenue:backfill` (one Stripe read per paying
   subscription; without `FROM_STRIPE` it uses list prices). Backfilled lines
   are kept out of "new this month".
3. **Give the team access:** `User.find_by(email: "…").update!(role: "sales")`,
   and a profile handle — the handle is their referral code
   (`/register?ref=<handle>`), and the cockpit credits signups to it.
4. **Stripe webhook:** add `customer.updated` to the events sent to
   `/api/v1/webhooks` (a card saved in the billing portal is copied onto a
   failing subscription and the open invoice retried). Keep `invoice.paid`,
   `invoice.payment_failed`, `customer.subscription.updated/deleted`.
5. **Stripe Smart Retries:** on, and "if all retries fail → cancel the
   subscription", so the ledger records the loss as a failed payment.
6. **Stripe customer portal:** create a portal configuration with
   *cancel subscription* turned off and put its id in
   `STRIPE_PORTAL_CONFIGURATION`, so every cancellation goes through thin.ly's
   flow (reasons and offers) instead of Stripe's.
7. **Stripe prices** need the lookup keys the app asks for: `creator`,
   `creator_year`, `influencer`, `influencer_year`, `business`,
   `business_year` (yearly switch and the cheaper-plan offer use them). The
   50%-off coupon (`thinly_stay_50_off_2_months`) is created on first use.
   **Yearly prices are $84, $288 and $984 since 2026-11-28** (`PlanCatalog`,
   `plans.ts`; they were $90, $290 and $990): create those three yearly prices
   in Stripe and move the `_year` lookup keys to them *before* this code goes
   live, or the site quotes less than Stripe charges. Customers already on a
   yearly plan keep their old price until you move them; their billing page
   shows the new list price meanwhile.
8. **Environment:** `SALES_GOAL_ARR` (default `1000000`), `SALES_GOAL_DATE`
   (default `2027-11-30`), `EARNING_PAGES_GOAL` (default `20000`, about 1% of
   the 2M+ creators Buy Me a Coffee says it has; see `PageMetrics`),
   `MAIL_POSTAL_ADDRESS` (shown in the weekly email's
   footer — US law asks for one in marketing email), `DEV_HOST` (the origin
   used in email links).
9. **Scheduled jobs** (`config/schedule.yml`, loaded when the Sidekiq worker
   starts): weekly results Mondays 14:00 UTC; failed-payment reminders daily
   15:00 UTC.
10. **Try it in Stripe test mode before live:** pause, 50% off, cheaper plan,
    yearly switch and the card-update portal call Stripe; they are covered by
    specs with Stripe stubbed, not yet by a real test-mode run.

## Behaviour changes worth knowing

- **Downgrades** now switch at once and Stripe credits the unused part of the
  old price. They used to swap the price with no credit at all while the page
  said "end of billing period".
- **Limit messages** say what was used up, when it frees up, and the plan that
  fits, with `upgrade: true` and a `suggestion` in the JSON.
- **Pricing page** no longer sells custom domains or data exports (neither
  exists) and says 50 links a month on Free, which is what Free gives.
- **Error toasts** show an error icon (every toast used to show a green tick).
- **Old links still work:** `/settings` → `/settings/billing`; the
  cancellation email's button now keeps the plan instead of opening pricing.

## Trying it locally

`bin/rails thinly:demo:sales` builds a book of synthetic customers (failing
cards, cancellations, quiet accounts, leads, a rep). Sign in as the rep from
`lib/tasks/sales_demo.rake` and open `/sales`. Nothing reaches Stripe and no
email is sent. Email previews: `/rails/mailers/payment_recovery_mailer` and
`/rails/mailers/weekly_results_mailer`.

Development delivers mail over real SMTP: don't sign up or ask for a password
reset with a real address while testing locally.
