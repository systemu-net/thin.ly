# thin.ly — the campaign platform

thin.ly started as a URL shortener. This document describes what it is now: a
place where someone brings a goal and a budget and leaves with a campaign that
is planned, launched link by link, and judged on what each dollar brought back.

It is written for whoever operates the product. For the supporter-payments
side specifically, see `SUPPORT_SETUP.md`.

Since 2026-11-28 the personal page (`/@handle`) leads the product: the home
page, the plans page and the app menu sell the page and what it earns, and
campaigns are presented as the way to grow it. Landing pages are no longer
sold; accounts that have one keep it, and the menu shows it only to them.

## The idea in one paragraph

A link shortener counts clicks. That answers a question nobody is asking. The
question a customer actually has is *"I have $500 — what do I do with it, and
did it work?"* thin.ly answers that in three moves: it **plans** (reads the
customer's page, picks channels for their audience, splits the budget), it
**equips** (one tracked link, platform-sized copy, targeting and step-by-step
setup per channel), and it **judges** (real visitors with bots removed, cost
per visitor and per conversion, a working / watch / cut verdict per channel and
the next action to take).

## What a customer sees

| Screen | Route (frontend) | What it does |
| --- | --- | --- |
| Home page | `/home` | Sells the personal page (make it, share it, get paid), promising only what the server has on (`features.support`, `.posts`, `.members`); campaigns appear as the way to grow it |
| Launch wizard | `/campaigns/new` | Brief on the left, live plan on the right; one click creates everything |
| Command centre | `/campaigns/:id` | Budget pacing, real visitors, cost, verdicts, next actions, launch kits |
| Campaigns | `/campaigns` | Every campaign with money and result |
| Pixels | `/pixels` | Saved retargeting pixels with consent modes |
| Earnings | `/earnings` | Creator support: Stripe connection, page settings, where supporters came from |
| Developers | `/developers` | API keys, REST and MCP quickstart (and the extension, once it has a listing) |

Top-level frontend routes must not be exactly seven letters or digits — Rails
reads those as short codes (`/pricing`, `/contact`, `/support` would all be
swallowed). See `onetime/src/routes.ts`.

## How it is built

```
brief ──► CampaignPlanner ──► plan ──► CampaignLauncher ──► campaign + channels + tracked links
            (rules, pure)        │
                                 └──► CampaignCopilot (optional AI: rewrites the words, never the money)

click ──► links#lookup_code ──► ClickJob (bot-filtered, click id) ──► destination ?tly_cid=…
                              └─► PixelBridge page when the campaign has pixels

conversion ──► /t.js on the customer's site ──► POST /api/v1/conversions/track
           ├─► or server-to-server POST /api/v1/conversions
           └─► or a support / membership paid on the customer's thin.ly page (recorded by thin.ly)

report ──► CampaignReport: totals, pacing, per-channel verdicts, insights
```

- **`CampaignCatalog`** — the domain knowledge as data: goals, audiences,
  channels (fit per audience, planning cost ranges, learning floor), launch
  targeting, and the service "fleet". Add a channel here and it appears in the
  planner, the API, the MCP server and the UI.
- **`CampaignPlanner`** — deterministic. Concentrates a small budget on few
  channels, never gives a channel less than its learning floor, holds a 10%
  reserve from $300 up, and says so when a budget is too small for paid ads.
- **`CampaignCopilot`** — Claude (`claude-opus-5-5`, structured output). Writes
  copy, targeting and rationale. Copy over a platform's character limit is
  dropped, not truncated. Needs `ANTHROPIC_API_KEY`; without it the planner's
  template copy is used and everything else works.
- **`SiteInspector`** — reads the customer's page to fill in the brief. It
  fetches a user-supplied URL, so it only speaks http(s) on default ports,
  refuses any host that resolves to a non-public address, pins the connection
  to the address it checked, and caps time and size.
- **`CampaignReport`** — visitors are people (bots counted separately, never in
  a cost figure). Spend is the customer's logged figure when there is one, an
  estimate from the daily budget otherwise — always labelled. Channels are
  compared on cost per conversion once at least two have a few conversions,
  and on cost per visitor until then.

## What is honest by construction

These are deliberate and worth preserving:

- Planning cost ranges are labelled as planning ranges everywhere they appear,
  and are replaced by measured cost as soon as there is any.
- thin.ly never touches ad accounts or money. The plan, the UI, the API docs and
  the MCP server instructions all say so.
- Bots, crawlers and link-preview fetchers never get a click id, never see the
  pixel bridge and never enter a visitor count (`BotDetector`).
- Paused, expired and over-cap mean the same for every link. Links made from
  the quick shortener, the extension, MCP or the API have link controls
  (`governance_enabled`) off; before 2026-11-26 pausing one on the Links page
  changed its label but not its clicks. Now a click honours the state either
  way; routing rules still need link controls on.
- Customer-facing copy avoids internal terms: the code says "governance", the
  product says Links, link controls, Controls and History. The pages live at
  `/links` and `/links/groups`; `/governance` and `/governance/campaigns`
  redirect there, keeping the query string.
- Pixels do not fire for visitors in the EU, UK or Switzerland — or when the
  country is unknown — unless the customer chooses "ask first" or attests they
  hold consent (`TrackingPixel#decision_for`).
- Public pages mention only what a customer can actually use: creator support
  when the server has it switched on, the browser extension when there is a
  store listing to install it from (`GET /api/v1/campaign_catalog` →
  `features.support`, `features.extension_url`).

## Who can touch what

Reports, the pause switch and pixels all trust the campaign a link sits in, so
that relation is enforced on the `Link` model rather than per endpoint:

- A link can only sit in a campaign its owner owns. A new link given any other
  campaign id — unknown, deleted, or someone else's — goes to the owner's
  Default campaign (the response's `link_campaign_id` says where it landed);
  moving an existing link to such a campaign is refused.
- A link that moves to another campaign leaves its channel.
- A link only fires pixels that belong to its own account
  (`Link#firing_pixels`), whatever is attached to the campaign.
- The server-to-server conversion endpoint only accepts a click id from a link
  owned by the calling account. The browser beacon has no key: it can only
  credit the click id the visitor arrived with, and is throttled.

## Plans and limits

Counters synced from Stripe product metadata are unchanged (`links`,
`qr_codes`, `brand_pages`, `campaigns`). The new limits are keyed by plan
**name** in `PlanEntitlements`, so no Stripe product needs editing:

| Plan | AI runs / month | Pixels | API keys | Support fee |
| --- | --- | --- | --- | --- |
| Free | 30 | 1 | 1 | 5% |
| Creator | 100 | 3 | 3 | 3% |
| Influencer | 300 | 10 | 10 | 2% |
| Business | 1,000 | 50 | 50 | 0% |

An active subscription whose name is not in the table is treated as Business.

The `campaigns` counter covers guided campaigns only (`Plan#campaigns_used`:
campaigns with a goal, whatever their state, until deleted). Link groups, the
Default one included, don't count and have no cap. `POST /api/v1/campaigns`,
which can only make a group, just throttles each person (20 a minute, 500 a
day) so a script can't pile them up.
Hitting a limit answers `429` with `"upgrade": true`, which the UI turns into a
link to the plans page.

## Configuration

| Variable | Needed for | Default |
| --- | --- | --- |
| `ANTHROPIC_API_KEY` (or the `anthropic_api_key` credential) | AI copy and debriefs | off — template copy |
| `REDIS_URL` | Throttling the public preview and the conversion beacon | required in production already |
| `DEV_HOST` | Short URLs, the `/t.js` snippet URL, MCP/API base URLs | required already |
| `SUPPORT_PAYMENTS_ENABLED=true` | Creator support | off |
| `STRIPE_CONNECT_WEBHOOK_SIGNING_SECRET` | Creator support webhooks | — |
| `EXTENSION_STORE_URL` | Offering the browser extension to customers | off — the extension is not mentioned |

New background job: `ConversionJob` on the `default` queue. No new cron entries.

Seven additive migrations (`20261126100001` – `…007`) plus three for support
(`…008` – `…010`). The two that touch large tables (`links`, `clicks`) add
nullable columns and build their indexes concurrently.

## API, MCP, extension

- **API keys** — `tly_…`, shown once, stored as a SHA-256 digest. A key works on
  every existing `/api/v1` endpoint in place of a session. Read-only keys are
  limited to GET. Keys cannot create or revoke keys.
- **MCP** — `POST /mcp`, Streamable HTTP, stateless JSON responses, API-key
  auth. Eleven tools; the writing ones are refused for a read-only key.

  ```bash
  claude mcp add --transport http thinly https://thin.ly/mcp --header "Authorization: Bearer $THINLY_API_KEY"
  ```

- **Browser extension** — `extension/` (Manifest V3, no build step, its own
  tests: `cd extension && npm test`). It is not published to the Chrome Web
  Store, and a customer cannot install it from a private repository — so the
  landing page, the Developers page and pricing say nothing about it until
  `EXTENSION_STORE_URL` is set to its store listing (https only). Set it and
  both pages offer "Add to Chrome". To try it yourself before then, see
  `extension/README.md` (load unpacked).

## Trying it locally

```bash
bin/rails thinly:demo:seed
```

creates `demo@thinly.test` (password in `lib/tasks/demo.rake`) with a campaign
nine days in — paced spend, real visitors next to filtered bots, conversions,
verdicts — a second campaign waiting to launch, and a support page with
attributed supporters. It never reaches Stripe, S3 or an AI model.
`bin/rails thinly:demo:reset` removes it.

When previewing the Vite app on `localhost`, do not keep the Rails-served
build (`localhost:<rails port>/`) open in another tab: cookies on `localhost`
are shared across ports, and the production build will validate the dev token
against production and sign you out.

## Known limits and what is not built

- **Not verified against live services:** retargeting pixels are the vendors'
  published snippets and have not been fired against real pixel ids — confirm
  each with the platform's own pixel helper before relying on it. Creator
  support has never run against a real Stripe account (see `SUPPORT_SETUP.md`).
- **No ad-platform connections.** Spend is typed in (or estimated); thin.ly
  does not read Meta, Google or LinkedIn. This is the largest remaining piece
  of "do it for me".
- **The pixel bridge changes the referrer.** A click that passes through it
  reaches the destination with thin.ly as the referrer. Campaign links carry
  UTM tags, so attribution on the customer's own analytics is unaffected.
- **Conversions are one bucket, except for Supporters.** A Supporters campaign
  (2026-11-28; offered only while `SUPPORT_PAYMENTS_ENABLED`) counts only
  `support` and `membership` conversions, which `Support` and `Membership`
  record themselves on the click that brought the person (one per membership,
  its value following what the member has paid). Every other goal still
  counts any reported event as a conversion.
- **No scheduled emails.** There is no weekly report or "your campaign ended"
  message yet.
- **Not built:** memberships, a shop, posts or supporter newsletters; custom
  short-link domains; team accounts.
