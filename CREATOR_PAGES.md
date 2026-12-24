# Creator pages: an Instagram-grade home for creators on thin.ly

**Status:** phases 1 and 2 built and tested locally on 2026-11-27, not deployed (see "Phase 1
as built" and "Phase 2 as built" in section 7); phases 3–7 are a plan. **Codename:** *Systemu*, after systemu.net (2019).
The owner built systemu.net, a photo-sharing network, by hand in Rails. The war took it
offline. This plan brings its ideas, and some of its code, back as the social layer of
thin.ly.

> **In one sentence:** every creator gets a page that looks and feels like Instagram,
> earns like Buy Me a Coffee and Patreon, and knows, as only thin.ly can, which post,
> link and campaign brought each follower, supporter and member.

The aim is a page creators are proud to share. Every shared page then invites the next
creator to join.

---

## Contents

1. [What a visitor sees](#1-what-a-visitor-sees)
2. [What a creator sees](#2-what-a-creator-sees)
3. [What fans get](#3-what-fans-get)
4. [What we take from systemu.net](#4-what-we-take-from-systemunet)
5. [What thin.ly already has](#5-what-thinly-already-has)
6. [How others do it, and where we win](#6-how-others-do-it-and-where-we-win)
7. [The seven phases](#7-the-seven-phases)
8. [Data model](#8-data-model)
9. [Photos and videos: upload, process, deliver](#9-photos-and-videos-upload-process-deliver)
10. [Money](#10-money)
11. [Trust, safety, privacy and legal](#11-trust-safety-privacy-and-legal)
12. ["Instagram-grade", made measurable](#12-instagram-grade-made-measurable)
13. [Revenue math](#13-revenue-math)
14. [Running costs](#14-running-costs)
15. [How each phase is built and checked](#15-how-each-phase-is-built-and-checked)
16. [Decisions for the owner](#16-decisions-for-the-owner)
17. [Not in this plan](#17-not-in-this-plan)
18. [The first page: @sdemian](#18-the-first-page-sdemian)

---

## 1. What a visitor sees

The page lives at `thin.ly/@handle`. Once custom domains are live, it can also live on
the creator's own domain. It shows **seven things, no more**:

| # | Element | What it does |
|---|---------|--------------|
| 1 | **Cover photo** | One wide photo across the top of the hero card, with the profile photo on its lower edge, the way LinkedIn does it. The creator uploads it and moves it within the frame; without one, it's a calm wash of the page's colour. (Until 2026-11-27 this was a strip of four post photos; see "Cover photo" after the phase notes.) |
| 2 | **Who they are** | Photo (with a ring when there's something new from the last 24 hours), name, verified tick, one-line bio. The counts: posts · followers · supporters. Buttons: **Follow**, **Support** (main), **Join** (when there are member tiers), **Message** (when allowed). |
| 3 | **Tabs** | Home · Posts · Members · Shop. A tab only shows when it has something in it. "About" sits on Home. |
| 4 | **Support card** | Today's card ("☕ × 1 3 5", name, message), plus **Make this monthly**, which turns support into a membership. It sticks in the right column on desktop; on phones it's a bottom bar with *Support · Join*. |
| 5 | **Posts grid** | Three columns of portrait (4:5) tiles. Up to three pinned posts come first. Small icons mark several photos, a video, or *members only* (a lock with the tier name). Hovering shows likes and comments. |
| 6 | **Highlights** | Round covers above the grid that open curated collections: "Commissions", "Behind the scenes", "Since 2019". |
| 7 | **Supporters wall** | Today's YouTube-style wall, now with photos of signed-in supporters. Each entry links to the post they supported, if there was one. |

**Opening a post.**
- **On desktop**, a viewer opens with the photos on the left and a panel on the right, the same layout as systemu.net's post page. The panel holds:
  - the caption, with #tags and @mentions;
  - **like · comment · save · share · Support this post**;
  - comments, with the creator's replies pinned;
  - "12 people supported after this post", if the creator chooses to show it.
- **On phones**, it goes full screen, and scrolling down moves through the creator's next posts. Double-tap likes.
- **For members-only posts**, visitors see a blurred preview with "Join *Inner circle* for $5/month to see this" or "Unlock for $3".

**Every post is a short link.** Each post has a page, `thin.ly/@handle/p/<code>`, and the
same code works as `thin.ly/<code>`. So QR codes, campaigns, click analytics and
supporter attribution work for posts without extra setup. Sharing a post shows its
first photo, the creator's name and the caption as the link preview.

---

## 2. What a creator sees

**As built (2026-11-27): the page is the editor.** A creator edits their page where visitors see it, not on a separate screen ("Your page" in the nav opens `thin.ly/@them`). See "One page, edited in place" after the phase notes. The original plan for this section follows.

A new **Your page** group in the left nav keeps to the seven-items rule:

> **New post** (button) · Posts · Members · Supporters · Shop · Messages · Page settings

**The composer:**
- **Photos.**
  - Drag photos in or pick up to 10.
  - Each photo is rotated upright automatically and stripped of hidden location data.
  - Crop each one (4:5, 1:1 or 1.91:1) and choose the focal point.
  - Drag to reorder.
- **Words.**
  - Caption, with **Write a caption** and **Suggest tags** (Claude, from the existing AI-runs allowance).
  - Alt text is suggested for every photo; you can edit it.
- **Who sees it:** Everyone · Followers · Supporters · Members (pick a tier) · Pay to unlock ($).
- **Comments:** Everyone · Supporters and members · Off.
- **Posting:** publish now or schedule. Optionally switch on **Ask for support on this post**.
- **After publishing:** copy the link, show the QR code, download a story-sized share image.

**Posts manager.**
- A grid or list of posts. Pin, archive or edit any post.
- Each post shows its numbers: views, likes, saves, link clicks, and the **supporters, members and money it brought**. That last one is thin.ly's attribution, applied to posts.

**Productivity targets**, measured with the same keystroke model as the Links page:
- Post one photo with a suggested caption in **≤ 20 s**, or **≤ 30 s** when typing a short caption yourself.
- Reply to a comment in **≤ 6 s**.
- Make a post members-only in **≤ 4 s**.

---

## 3. What fans get

- **An account at the moment they want one.** The first time a visitor taps Follow, Like, Comment or Join, they sign up in one step: **Google** (already built) or an **email sign-in link**, with no password. Fan accounts skip the link-shortener onboarding and land on their feed. **Make my own page** is always one tap away; that's the growth loop.
- **Following:** posts from creators they follow, plus members-only posts they've unlocked, newest first.
- **Saved:** systemu.net's SAVED tab, back.
- **Notifications:** a bell; email (new posts from creators they're a member of, a weekly digest of follows, replies to their comments and supports); and phone push once the page is installed as an app (iOS 16.4+ and Android).
- **Memberships they manage themselves:** change tier, change card or cancel in Stripe's own portal, on the creator's account.

---

## 4. What we take from systemu.net

systemu.net (`/Users/sdemian/sdemian/systemu-net/systemu-net`) is a Rails, Postgres and
CarrierWave/S3 photo network:
- posts with several photos;
- likes, comments, saved posts, follows and hashtags;
- search for people and #tags;
- direct messages with live delivery (ActionCable);
- online status.

We **port the ideas and the domain model, and rebuild the experience** in thin.ly's React
and Tailwind front end.

| systemu.net had | In thin.ly we… |
|---|---|
| `Post` + `Photo` (several photos per post, carousel) | Port as `Post` + `PostMedia` (photos now, video in phase 7). Processing runs in the background; location data is stripped; type and size are checked; members-only media stays private. |
| `Like` (unique per user and post) | Port as `PostLike`, with a counter cache, rate limits and an owner check on unlike. |
| `Comment` | Port with one level of replies, creator pin and hide, comment rules and filters. |
| `Bookmark` (the SAVED tab) | Port as `PostSave`, shown as **Saved**. |
| `Follow` (user → user) | Port as profile follows. The `followers_count`/`following_count` columns and the `allow_follow` and `show_followers` privacy flags already exist on `profiles`. `PublicProfile.tsx` already has *"Phase 3: Follow / Message land here"* placeholders. |
| `HashTag` + `PostHashTag` (`#\w+` extraction) | Port the extraction. Tags are stored lowercase with a unique index and inserted with `ON CONFLICT`. |
| User and #tag search (`LIKE`) | Rebuild on Postgres `pg_trgm` + full-text search. |
| `Conversation` + `PersonalMessage`, `NotificationsBroadcastJob`, `NotificationsChannel` | Port the domain (the `between` and `participating` scopes, the broadcast job) to thin.ly's ActionCable on Redis, which already exists. The channel authenticates with thin.ly's JWT cookie instead of a cookie session. The UI is rebuilt in React. |
| Online status (`AppearancesChannel`, a Redis key per user) | **Leave out.** Little value, and a privacy cost. |
| Profile header (photo, name, Send Message, Edit Profile, counts, bio) and a POSTS/SAVED grid; post page (photos left, panel right); feed card (header, photo, like/comment/save, "X and Y like this", caption with #tags, time, add a comment) | Reuse the layouts and their feel, redrawn in thin.ly's bento tokens, with dark mode. |
| Feed of *every* post (the following feed was commented out) | A real following feed with cursor paging. |
| Twitter sign-in | **Leave out**: the X API is now paid and limited. thin.ly has Google; Apple can come later. |
| jQuery, CoffeeScript, Bootstrap 4, Turbolinks, Dropzone | **Leave out.** We use React, Tailwind and native drag-and-drop. |
| CarrierWave versions: 1080×1080 "standard", 100×100 thumbnail | Replace with responsive sizes from 320 to 1440 px in WebP, plus a blur placeholder and the true width and height. |
| The owner's own posts and the five README screenshots | An optional **heritage import** to @sdemian (see section 18). |

**Lessons from a code review of systemu.net.** Each becomes a test in the new build:

1. `CommentsController#comment_params` permits `:user_id`, so anyone could comment as anyone else.
2. `LikesController#destroy` and `CommentsController#destroy` look a record up by id with no ownership check, so anyone could remove anyone's like or comment.
3. `RelationshipsController` has no `authenticate_user!`.
4. `PostsController#index` shows every user's posts to every user. There's no privacy model.
5. Uploads have no server-side type or size check (only Dropzone's 10 MB in the browser). Originals keep their EXIF data, including GPS location.
6. `Post#is_liked` and `#is_bookmarked` run a query per post, so the feed makes N+1 queries.
7. Hashtag creation isn't safe under concurrency. With no unique index on the tag name, duplicate tags can appear, and `#Art` and `#art` count as two different tags.

→ Every endpoint in this plan gets an **authorization matrix spec**: owner, member, supporter,
follower, signed-in, anonymous and blocked, against every action.

---

## 5. What thin.ly already has

- **Profiles:** `profiles` has handle, bio, accent, verified, socials, the privacy flags (`is_public`, `show_followers`, `allow_follow`, `allow_messages`) and follower counts. `PublicProfile.tsx` shows links with sparklines.
- **Support:** `support_pages` and `supports` hold one-time support on **Stripe Connect Standard with direct charges**. The fee falls with the plan: **Free 5% · Creator 3% · Influencer 2% · Business 0%**. There's the YouTube-style supporters wall with replies, and attribution: click id → link → campaign → channel on every support. `SUPPORT_SETUP.md` lists what's missing: memberships, shop, posts and gallery, supporter emails, and the guard that stops a member's subscription being read as a thin.ly plan.
- **Uploads:** `S3Uploads` makes presigned direct-to-S3 uploads (JPEG, PNG, GIF, WebP) and reads objects back for Claude vision, which alt text will use. CarrierWave/fog also writes to S3.
- **Infrastructure:** Sidekiq, sidekiq-cron, ActionCable on Redis, CloudFront in front of the app.
- **Links and campaigns:** short links, QR codes, click analytics with country and device, campaigns with spend and results, and custom domains (the CloudFront setup is being finished in its own session).
- **Growth:** invite codes already ride on public pages ("Carries this creator's invite code"), so sign-ups that come from a page are measurable from day one.
- **AI:** copilot runs with a per-plan allowance (`PlanEntitlements`).

---

## 6. How others do it, and where we win

| | Buy Me a Coffee | Patreon | Ko-fi | Instagram | Linktree | **thin.ly creator pages** |
|---|---|---|---|---|---|---|
| Visual posts and grid | basic | yes | basic | best | no | **Instagram-grade** |
| One-time support | yes | limited | yes | gifts only | some | **yes (built)** |
| Memberships | yes | yes | yes | subscriptions | no | **phase 3** |
| Shop | yes | yes | yes | some | yes | **phase 5** |
| Follow, feed, comments | light | yes | light | best | no | **phase 4** |
| Which post or link brought each supporter | no | no | no | no | partial | **yes: short links + attribution** |
| Your own domain | no | no | no | no | no | **yes** |
| Fee on creator income | 5% | 5–12% (by plan and join date) | 0% on tips, fees on the rest unless on a paid plan | Apple/Google fees on subscriptions | varies | **5% → 0% as the plan grows** |
| Put money behind a post and see the return | no | no | no | boosts (reach only) | no | **campaigns: supporters per dollar** |

Competitor fees are as last published and need checking before any of this goes into
marketing.

**Pitch to a creator:** *"Post like on Instagram, earn like on Patreon, keep up to 100%,
and see exactly which post paid."*

---

## 7. The seven phases

Every phase ships behind a per-creator switch. It goes to @sdemian and about ten friendly
creators first, then to everyone once its "done when" list is green. Weeks are build
time.

```
●  Phase 1  Foundations ................................ ~1.5 weeks
│           fan accounts · photo pipeline · share previews · new-supporter email · report & block
●  Phase 2  Posts and the grid ......................... ~2 weeks
│           composer · grid · post viewer · highlights · post = short link · insights · "Made with thin.ly"
●  Phase 3  Memberships ................................ ~2 weeks
│           tiers · Make this monthly · members-only posts · member emails · self-service
●  Phase 4  Follow, likes, comments, feed .............. ~2 weeks
│           follow · like · comment · save · notifications · following feed · push
●  Phase 5  Shop and paid posts ........................ ~1.5 weeks
│           digital products · commissions · pay to unlock · supporter covers the fee · gifts
●  Phase 6  Discovery and growth ....................... ~2 weeks
│           Explore · search · Instagram import · share cards · embeddable button · page on your domain
●  Phase 7  Messages, community and video .............. ~3 weeks
            messages · members' group chat · polls · short video · 24-hour moments · installable app
```

Memberships come before likes and comments on purpose. Recurring income for creators is
the strongest reason to join and the strongest reason to stay, and the $1M goal needs it
early. Social features then make the pages feel alive.

### Phase 1: Foundations (~1.5 weeks)

**Customers get:**
- one-step fan accounts;
- link previews that show the creator's own name and photo (today every `/@handle` shares the generic thin.ly preview, because the app shell's `static/ui.html` is the same for every page);
- an email to the creator the moment someone supports them (missing today);
- Report and Block.

**We build:**
- **Fan sign-up:** `POST /api/v1/fans/sign_in_link` (email link, 15-minute single-use token) plus the existing Google flow. `users.onboarding = "fan"` hides link tools until the fan chooses to make a page.
- **Photo pipeline v1** (section 9): presign, a private S3 prefix, `MediaProcessJob` (libvips), sizes, blur placeholder, a `media.thin.ly` CDN, and signed URLs for private media.
- **Server-rendered previews:** Rails serves the app shell for `/@handle` and `/@handle/p/:code` with that page's title, description, image, Twitter card and JSON-LD (`Person`, `ImageObject`). The same works later on custom domains.
- **Safety and notices:** `notifications` (the in-app record), the new-supporter email, `reports`, `blocks`, and an admin queue for reports.
- **Legal (owner actions):**
  - update the Terms (user content licence, prohibited content);
  - publish community guidelines;
  - register a DMCA agent with the US Copyright Office;
  - start Meta's app review for Instagram import, which takes weeks, so phase 6 isn't blocked.

**Done when:**
- a fan signs up in ≤ 2 taps;
- a 12-megapixel phone photo comes back as a ≤ 150 KB 1080-px WebP with blur placeholder in < 5 s, with no GPS data left in any stored file;
- `/@handle` previews show the creator in iMessage, WhatsApp, X, LinkedIn and Slack (checked by fetching each page as those crawlers);
- the supporter email arrives in < 1 minute.

### Phase 1 as built (2026-11-27)

**What customers get**

- **Fan accounts.**
  - "Sign in" on every creator page opens a sheet with two ways in: **Continue with Google**, or an email that gets a **6-digit code** they type on the same page.
  - The email also has a link (`/sign-in/link`), which signs in only when they tap it, so mail scanners can't use it up.
  - A fan has a private profile with a handle like `anna-k7f2`. They have no Stripe customer, no default campaign and no ops "new signup" email, and they stay out of the cockpit's signups, leads and referrals.
  - `/following` lists the creators they support, including supports they made earlier as a guest with the same email, and the people they blocked.
  - **Make my page** gives them everything a creator gets at signup.
- **Report and block.**
  - "⋯" on every page → **Report this page** (anyone, signed in or not; 11 plain reasons) or **Block @handle**.
  - Creators block a supporter who paid while signed in, from Earnings.
  - A block works both ways: no new supports, and the blocked person's supports leave the public wall.
  - Child-safety reports page the restricted on-call contact by reference only; self-harm and violence reports notify admins. Reports about the Creator Launch reviewer never go to that reviewer or the shared pager.
  - Admins work the queue at `/admin/reports`: dismiss, acted on, or make the page private.
- **The new-supporter email**, the moment Stripe confirms a support, once per support. It can be switched off under Settings → Billing → Emails. There's an in-app notice too (`/api/v1/notifications`); the bell is phase 4.
- **Link previews** for `/@handle`: the creator's name, bio, photo, canonical address and JSON-LD. Private and unknown handles get `noindex`. Verified for X, LinkedIn, Slack, Facebook/WhatsApp and iMessage crawlers.
- **The photo pipeline** (no screen uses it yet; the composer is phase 2):
  - presign → direct upload → a job that makes upright WebP sizes, a grid tile and a blur placeholder;
  - every bit of EXIF, GPS included, is removed from variants. Pilot originals stay private pending review;
  - private photos get signed addresses;
  - a daily clean-up of abandoned uploads.

**Different from the plan**
- **ImageMagick (through `image_processing`) instead of libvips.** Production already installs ImageMagick (`.ebextensions/01_packages.config`), and libvips isn't packaged there. Switching later is a one-line backend change plus the library on the servers.
- **A ~160-byte blurred WebP data URI instead of a blurhash.** The browser shows it directly, with no decoder.
- **Production intake is disabled by default.** Follow the [safety runbook](deploy/creator-media/SAFETY.md) before enabling photos.

**Measured**
- A 12-megapixel, 9.9 MB photo processes in **1.9 s**. Its 1080-px size is **52 KB** (the target was ≤ 150 KB) and the placeholder is **159 bytes**.
- Tests prove that no stored file keeps EXIF or "GPS" bytes after processing.
- Specs: 84 new, and the full suite passes.

**Before production** (owner and ops)
1. **Media storage.** A private bucket in `MEDIA_BUCKET`, served through a CloudFront distribution for `media.thin.ly` (`MEDIA_CDN_HOST`) with Origin Access Control.
   - Members-only photos come in phase 3. Their `media/private/*` paths need a trusted key group, with `MEDIA_CDN_KEY_PAIR_ID` and `MEDIA_CDN_PRIVATE_KEY`.
   - The app's IAM role needs `s3:PutObject`, `GetObject`, `DeleteObject` and `HeadObject` on that bucket.
   - Without `MEDIA_BUCKET`, production refuses uploads (503) rather than writing to instance disk.
2. On a production server, `magick -list format` should show WEBP. If it lacks HEIC, iPhone HEIC uploads fail with a clear message. (iPhones usually send JPEG to the web anyway.)
3. Run the five migrations (`20261127140001` to `140005`). `media_cleanup` is in `config/schedule.yml`.
4. Legal: Terms update (user content), community guidelines, registering a DMCA agent, and a child-safety reporting runbook before phase 2 makes photos public.

**Development note (fixed 2026-11-27).** Development no longer writes to the real S3 bucket. Avatars, QR codes and page-builder images are kept under `public/uploads` and served at `/uploads/...`; creator-page photos stay in `tmp/media`. Test runs use `tmp/uploads-test`. One setting decides all of it (`UploadStorage` in `config/initializers/carrierwave.rb`), and `UPLOADS_STORAGE=s3` opts development back into the real buckets on purpose. `bin/rails thinly:dev:rebuild_uploads` remakes, locally, the avatars and QR codes that older local records point to.

### Phase 2: Posts and the grid (~2 weeks)

**Customers get:**
- the page from section 1: cover strip, highlights, grid, post viewer, pinned posts;
- the composer from section 2, with AI captions, tags, alt text and scheduling;
- a short link, QR code and story-sized share image for every post;
- post insights (views, clicks, supporters, $);
- **Support this post**;
- a footer on every public page: **Made with thin.ly · Create your page**, carrying the invite code.

**We build:**
- `posts`, `post_media`, `collections`, `collection_posts`.
- Studio composer and manager. Public grid and viewer with cursor paging. Post pages with server-rendered previews.
- Each post creates a thin.ly link to its own page, so clicks, QR codes and campaign attribution work unchanged.
- `supports.post_id` for **Support this post**.
- Engagement counters: views from a daily per-post rollup, not a row per view.

**Reused:** systemu.net's post, photo and hashtag model and its post-page layout.

**Done when:**
- posting meets the productivity targets;
- public page p75 LCP ≤ 1.8 s on a mid-range phone on 4G, with CLS ≤ 0.05;
- every photo has alt text;
- the grid scrolls at 60 fps on an iPhone-12-class phone;
- a post shared to WhatsApp shows its photo.

### Phase 2 as built (2026-11-27)

Behind the per-creator switch: `bin/rails "thinly:creator_pages:enable[handle]"` (and `:disable`, `:list`),
or `CREATOR_FEATURES=posts` for everyone. Development defaults to `posts,members`
for every creator. Set `CREATOR_FEATURES=""` to exercise individual opt-ins instead.
To run without a tunnel, start Rails on localhost:3000, then run
`VITE_API_URL= VITE_BACKEND=http://localhost:3000 npm run dev` in onetime.

**What visitors get**
- **The page:**
  - a cover strip of four photos (pinned posts first, then the latest), each kept on its focal point (replaced on 2026-11-27 by one cover photo the creator chooses; see "Cover photo");
  - a **Posts · Home** tab bar, where Home holds the support card, links and supporters wall, and the hero's **Support** and **View links** switch to Home;
  - highlights;
  - a three-column grid of 4:5 tiles, up to three pinned posts first, with icons for several photos and for pins.
  - The first page of the grid comes with the profile, so the page paints in one request; more loads as you scroll (cursor paging, 24 a page).
- **The viewer:**
  - **Desktop:** photos on the left, the panel on the right, ←/→ between posts, Esc to close.
  - **Phone:** full screen, and scrolling down moves through the older posts.
  - **Photos:** swipe or arrows, the focal point kept in frame at the post's shape, a blur placeholder while loading, and `srcset` sizes.
  - **Panel:** the caption with #tags and @mentions; **Share** (the post's short link), **QR code** and **Support this post**, which opens the support card credited to that post. "12 people supported after this post" shows when the creator turns it on.
  - **Address:** it follows the post (`/@handle/p/<code>`), and Back closes the viewer.
- **Every post** has:
  - a short link (`thin.ly/<code>`, which redirects to the post);
  - a QR code;
  - a link preview with a large photo, the caption and `SocialMediaPosting` JSON-LD.
- **A footer on every page:** "Made with thin.ly · Create your page →", carrying the creator's invite code.

**What creators get**
- **Your page** in the nav (it replaces "View my page" once posts are on), the posts manager:
  - Posted, Scheduled, Drafts and Archived tabs;
  - each post's views, link clicks, supporters and money;
  - pin, edit, share, archive and delete;
  - a highlights editor: name, posts in order, and the cover.
- **The composer:**
  - write up to 2,200 characters, attach photos, or both. Publishing and scheduling require nonblank text or at least one ready photo. Every attached photo must be ready;
  - up to 10 photos, each uploading the moment it's added, then made upright with location data removed;
  - **Shape:** 4:5, 1:1 or 1.91:1;
  - **Focal point:** a tap on the photo, which re-cuts its grid tile;
  - **Order:** drag, or use the arrow buttons;
  - **Alt text:** suggested for every photo as soon as they're ready (one request for the whole post), and editable;
  - **Write a caption:** one AI run, with tags offered as chips;
  - **Options:** "Ask for support on this post", and "Show how many supported after it";
  - **Posting:** post now, schedule, or save a draft.
  - **Afterwards:** the link, the QR code and a 1080×1920 story image drawn in the browser.
- **Scheduling:** `publish_due_posts` runs every minute. A post that can't go out, such as one with a held photo, returns to drafts with a notice.

**Safety**
- Production creator photos require the child-safety gate and Rekognition. Setting `MEDIA_MODERATION=off` closes intake. Local checks do not send photos to either provider.
- Rekognition flags explicit content, violence, visually disturbing content or hate symbols at ≥ 80% confidence. The [approved creator pilot](deploy/creator-media/SAFETY.md#phase-1-manual-pilot) holds **every** photo, including covers, without requiring Hive.
- The [hybrid pilot](deploy/creator-media/SAFETY.md#phase-2-hybrid-pilot) still requires an individual upload grant. Only creators with a separate `photo_auto_approval` grant at upload and release skip human review, and only after both Hive Combined and Rekognition clear the photo.
- The [founder pilot](deploy/creator-media/SAFETY.md#founder-pilot) limits uploads to one designated admin. Both modes require the same grants for automatic release: `founder` requires both checks, while `founder_rekognition` uses only Rekognition and does not match known abuse material.
- [All creators with Rekognition](deploy/creator-media/SAFETY.md#all-creators-with-rekognition) uses `creators_rekognition`. Creators with posts need no personal grants. Clean results release automatically without Hive, flags stay private, and failed checks never release files.
- [Creator Launch Mode](deploy/creator-media/SAFETY.md#creator-launch-mode) uses `creator_launch`. Same Rekognition policy, except the sole photo reviewer cannot upload post photos or covers. A separate escalation inbox is optional. Reports about the reviewer stay hidden from them and open for independent review. Only a safe independent inbox receives a reference; without one, no email is sent.
- Both founder modes and `creators_rekognition` require at least two trained responders with confirmed alert addresses. Reports and safety alerts about a responder are restricted to other responders.
- Held photos wait under Team → Reports → **Photo review**. Pilot reviews are restricted to named responders other than the uploader. They can allow, reject or escalate to restricted preservation. A post with a held photo can't go out.

**Different from the plan**
- Photos are the phase 1 `media_assets` rows with `post_id`, `position` and `alt_text`, not a separate `post_media` table.
- Only "everyone" can see a post for now: followers, supporters, members and pay-to-unlock come with phases 3–5, and comment settings with phase 4.
- **Claude:** Opus 5.5 at low effort with JSON output.
  - Alt text doesn't count against the AI allowance, because it's accessibility. It's recorded as `copilot_runs.kind = "alt_text"` so its cost can be watched.
  - A post published before its alt text arrived gets it filled in afterwards by `PostAltTextJob`. A creator's own words are never replaced.
- **Preview image:** the photo is served to crawlers as a JPEG made when asked (`…/posts/<code>/share.jpg`, cached a year). Whether WhatsApp shows WebP previews is unconfirmed (see the notes below).
- There's no separate "choose cover photos" screen: pinning a post puts it first in the cover strip. (The strip is gone since 2026-11-27; the cover is now one photo the creator uploads on the page.)
- **Found and fixed on the way:** link-preview crawlers that send `Accept: */*` (Facebook/WhatsApp, Slack, X) got a 404 for `/@handle` pages, which affected phase 1 previews too. `/@…` addresses now answer them.

**Measured** (locally, with synthetic photos; not on a phone)
- **Photo prepared:** a photo was ready in under 4 s, processed in the web process (development only).
- **CLS:** 0 while the public page loads (target ≤ 0.05).
- **LCP:** not measured on a production build. 2.8 s on the unbundled development server means nothing. Real visits now report it (see "Page speed from real visits" below), and that is where ≤ 1.8 s at p75 gets proven.
- **Posting with a suggested caption** is three actions: add photo, Write a caption, Post now. Adding the upload wait (~2–4 s) and the suggestion (~3–6 s, estimated) gives an estimated 12–15 s against the 20 s target. Not timed on a phone.
- **Preview image:** a WhatsApp-style request (`Accept: */*`) gets the post's title, large card and a 1080×1350 JPEG.
- **Specs:** 62 new (55 for posts, 7 for page speed), including the authorization matrix for every endpoint and an EXPLAIN check that the grid query uses its index. The full suite (2,332) passes.

**Before production** (owner and ops)
1. Run the five migrations `20261127160001` to `160005`. `publish_due_posts` is in `config/schedule.yml`.
2. **Rekognition:** the new `aws-sdk-rekognition` gem is in the Gemfile, and the app's IAM role needs `rekognition:DetectModerationLabels`.
3. Switch posts on for @sdemian and the beta creators.
4. **CDN CORS:** media.thin.ly should allow `GET` from thin.ly, so the story image can include the photo. Without it, the image is made with the name and link only.
5. Run the Web Vitals migration (`20261127170001`). After a week of beta traffic, read Team → **Page speed** on phones: that's the speed "done when".
6. **Before any public photo intake:** complete provider enrollment, training and drills in the [safety runbook](deploy/creator-media/SAFETY.md).

**Not built yet from this phase:** the heritage import for @sdemian (§18).

**Page speed from real visits** (added the same day)
- **What's measured:** every visit to a creator page or a post measures its own Core Web Vitals (LCP, INP and CLS, plus FCP and TTFB to explain them) with Google's `web-vitals` library.
  - The library loads after the page, in its own 3.6 kB file.
  - It sends once, as the visitor leaves.
- **What's kept:** the page kind (creator page or post), phone or desktop, and the numbers. No cookies, no address, no IP and nothing about who visited.
  - Creators viewing their own page aren't counted, and neither are crawlers.
  - Values that can't be real are dropped, and one place can send at most 30 a minute.
- **How it's stored:** daily counts per value range (`web_vital_buckets`), not a row per visit: 0.1 s steps for load times, 25 ms for taps, 0.01 for layout shift.
  - p75 is read back to within one step and rounded up, so "meets target" is never flattering.
- **Where to read it:** Team → **Page speed** (admins), with 7, 28 or 90 days, and all pages, creator pages or posts.
  - Phones and desktop are side by side, and each target shows "meets", "misses", or "too few visits" (under 50).
- **Checked:**
  - real visits in the browser pane counted correctly (desktop on a creator page, a phone on a post), and the creator's own visit wasn't;
  - the page read synthetic data correctly;
  - 7 new specs.

**Notes on WebP previews:** Meta documents [size and shape, not formats](https://developers.facebook.com/documentation/business-messaging/whatsapp/link-previews/), and [some guides](https://www.ctrl.blog/entry/webp-ogp/) report WebP working where [others advise JPEG](https://abacktools.com/blog/whatsapp-open-graph-tags), hence the JPEG.

### Phase 3: Memberships (~2 weeks)

**Customers get:**
- tiers (name, monthly or yearly price, benefits, welcome note);
- **Make this monthly** in the Support card;
- members-only posts with blurred previews;
- a members list with tier, since-when and total paid;
- an email to members for each new members-only post;
- members manage their own membership in Stripe's portal.

**We build:**
- `membership_tiers`, `memberships`.
- Stripe Checkout in subscription mode **on the creator's connected account**, with `subscription_data.application_fee_percent` set from the fee ladder.
- Connect webhooks for created, renewed, payment failed, cancelled and refunded.
- **A hard guard, with its own spec:** a Connect event (one that carries `account`) is never handled by the thin.ly plan-subscription webhook. `SUPPORT_SETUP.md` names this risk.
- Members-only media only through signed URLs. Tier counts per plan, as proposed in section 16.

**Done when:**
- in Stripe test mode, every lifecycle event changes access correctly, and replaying any event changes nothing;
- no members-only image can be fetched without a valid signed URL (spec plus manual curl);
- a thin.ly plan never changes because of a member's payment.

### Phase 3 as built (2026-11-27)

Behind its own switch: `bin/rails "thinly:creator_pages:enable[handle,members]"`, or `CREATOR_FEATURES=posts,members` for everyone. Members-only posts also need posts on. Without the switch, nothing changes.

**What visitors get**
- **A Members tab** (Posts · Members · Home): each tier with its price, what members get, and **Join for $5/month**. A **Join** button sits in the hero next to Support.
- **Make this monthly** in the Support card. Ticking it turns the button into "Support $5/month" and hides the name and message fields, since a monthly supporter shows up as a member under their account's name.
- **Joining needs an account**, so members can change or cancel later. A visitor who isn't signed in gets the one-step sign-in sheet ("Join thin.ly to become a member"), then goes straight on to Stripe Checkout. Back on the page: a thank-you and the tier's welcome note.
- **Members-only posts, for everyone else:**
  - the grid shows the post's blur with a lock, never the photo;
  - the viewer says "For Inner circle members", with **Join for $5/month to see this** and "Already a member? Sign in". The sign-in sheet opens over the viewer, and the post opens once they're in;
  - no caption, tags or photo address reaches them;
  - link previews have no photo, read "A members-only post by …", and aren't indexed. The share image is a 404;
  - the cover strip only used posts everyone can see (it's gone now; a cover photo is never members-only), and a highlight with a members-only cover shows only its blur.
- **Members:** members-only posts open for them, marked "For members". **Your creators** lists each membership (tier, price, renews or ends on, status) with **Manage card or cancel** (Stripe's own portal, on the creator's account) and **Email me new members-only posts**. Those emails have a one-click unsubscribe.

**What creators get**
- **Earnings → Members** (Support · Members tabs):
  - **Numbers:** members now; every month (before fees; a yearly member counts as a twelfth); paid in all (less refunds).
  - **Tiers:** new and edit (name, price per month or year, up to 8 things members get, a welcome note). A new price is for new members; current ones keep theirs. **Retire** keeps a tier for its members and for the posts kept for it, and **Bring back** undoes it. A tier nobody uses can be removed.
  - **Plan counts:** Free 1 · Creator 3 · Influencer 10 · Business unlimited. They're checked when a tier is made and when one is brought back.
  - **Members list:** now or ended; name, email, tier and price, since, paid in all, and where they came from (a post, a link or the page). Notes for "payment didn't go through" and "ends 3 Jan".
- **The composer's "Who sees it":** Everyone, All members, or a tier "and above". A members-only post's photos move to private storage when it's saved, and back again if it goes public.
- **The posts list** marks members-only posts.
- **When someone joins:** a notification ("Fiona joined Inner circle ($5/month)") and an email, if the creator gets support emails. The member gets a welcome email with the note.
- **Each new members-only post** emails the members it opens for, once.

**How the money works**
- Stripe Checkout in subscription mode on the **creator's own Stripe account** (direct charges). thin.ly's cut is `application_fee_percent`, taken from the fee ladder when they join.
- **When a creator's plan changes,** a daily job (`membership_fee_sync`, 04:15 UTC) moves their existing members' subscriptions to the new fee.
- The Stripe product and price are made the first time someone joins, not when a tier is set up. A member who joins again reuses their Stripe customer on that creator's account.
- **What it earns thin.ly** (illustration, assumed numbers: 100 members at $5/month, Free plan): $500/month to the creator before Stripe's fee, and $25/month (5%) to thin.ly. The same creator on Creator pays 3%, so $15/month plus the plan.

**How access follows Stripe** (the Connect webhook, `/api/v1/webhooks/connect`)

| Event | What changes |
|---|---|
| `checkout.session.completed`, `…async_payment_succeeded` | Active; the welcome emails and notification go out once |
| `checkout.session.expired` | Never started: closed |
| `customer.subscription.created` / `updated` | Status, renewal date, "cancels at period end" |
| `customer.subscription.deleted` | Ended: posts lock again |
| `invoice.paid`, `invoice.payment_succeeded` | The payment is counted once per invoice; a failed one recovers |
| `invoice.payment_failed` | "Payment didn't go through": access stays while Stripe retries |
| `invoice_payment.paid` | Links the payment, so a refund finds it |
| `charge.refunded` | The refund comes off "paid in all" |

- Every event must come from the creator's own Stripe account, and each event is handled once. Replaying any of them changes nothing.
- **The hard guard:** the plan webhook ignores any event that carries an `account`, before it records it as handled. A member's payment can't touch a thin.ly plan (it has its own spec).

**Photos for members**
- Kept under `media/private/…` and served only through signed addresses: CloudFront signed URLs in production, `?sig=` in development and tests. The addresses expire.
- Going members-only copies each size to a private key, deletes the public copy, and clears it from the CDN.

**Different from the plan**
- **"And above":** a tier-gated post opens to that tier and to any membership costing at least as much a month. "All members" opens to everyone current.
- **Make this monthly** is a membership at the supporter's own amount. It opens "All members" posts, and tier posts whose tier costs no more a month.
- **Retired tiers:** a locked post kept for a retired tier offers the cheapest tier that still opens it, or no Join at all. A tier that posts are kept for is retired, not deleted, so those posts don't open to everyone.
- **Payment failed:** a member whose payment failed keeps access while Stripe retries ("past due"); it ends when the subscription does.
- **Edits don't email:** making an already-published post members-only doesn't email members. Only publishing one does.
- **Found and fixed on the way:** the grid, the viewer and highlights didn't send the visitor's sign-in, so members would have seen their posts locked. They do now.

**Checked**
- **Specs:**
  - 31 for memberships: 9 for the lifecycle (each event, replays, other accounts, the guard), and 22 for joining, tiers, the members list, Your creators, members-only posts, signed photos and the fee job;
  - the full suite (2,363) passes;
  - RuboCop and Brakeman are clean.
  - Frontend type-check and build pass; lint has one older warning in a file this phase didn't touch.
- **In the browser, locally:**
  - made a tier and turned a post members-only;
  - as a stranger, on desktop and phone: the locked tile and viewer, the sign-in sheet over the viewer, the Members tab, and Make this monthly ticked (not paid);
  - as a test member (made directly in the database, no Stripe): the post opens through its signed address, the Members tab says so, and Your creators shows the membership; the email switch works both ways;
  - as the creator: the Members page lists them.
  - The test member was removed afterwards.
- **With curl:** no signature 403, a wrong one 403, a valid one 200, and the old public copy 404. The crawler preview has no image and is noindex.
- **Not checked:** any real Stripe call. Joining, Make this monthly, the portal and every webhook ran against stubbed Stripe in specs only.

**Before production** (owner and ops)
1. Run migration `20261127180001`. `membership_fee_sync` is in `config/schedule.yml`.
2. **Connect webhook events:** on the Connect endpoint (`/api/v1/webhooks/connect`), turn on `checkout.session.completed`, `checkout.session.async_payment_succeeded`, `checkout.session.expired`, `customer.subscription.created`, `customer.subscription.updated`, `customer.subscription.deleted`, `invoice.paid`, `invoice.payment_succeeded`, `invoice.payment_failed`, `invoice_payment.paid` and `charge.refunded`.
3. **CloudFront:** set `MEDIA_CDN_DISTRIBUTION_ID`, so photos made private are cleared from the CDN. The signing key from phase 1 (`MEDIA_CDN_KEY_PAIR_ID`, `MEDIA_CDN_PRIVATE_KEY`) signs their addresses.
4. **One run in Stripe test mode** (owner, with the Stripe CLI forwarding Connect events): join a tier, renew with a test clock, fail a payment, recover it, cancel in the portal, and refund. Watch the post lock and open on the page at each step, and check the creator's thin.ly plan never moves.
5. The member portal's settings are made on each creator's Stripe account the first time a member opens it (`creator_accounts.stripe_portal_configuration_id`): email, invoices, card, and cancel at period end.
6. Switch members on for @sdemian and the beta creators.

### One page, edited in place (2026-11-27)

The owner asked for it: no separate screens that edit the same page in another layout, and Support up front, as on Buy Me a Coffee. The original §1 design already said so ("the card sticks in the right column on desktop; on phones it's a bottom bar").

**For everyone**
- **Wide screens (960 px and up):** under the hero card (the cover photo, with the profile photo on it, then who they are) and the divider, two columns. The main column has **Posts · Links**. The right column, 340 px, stays in view and holds the **Support card**, **Membership** (the tiers, with Join) and **recent supporters** (the latest 5, then "Show more"). A right column taller than the screen sticks by its bottom.
- **Phones:** one column. A bottom bar ("☕ Support · Join") opens Support and Membership in a sheet. Recent supporters sit under Links.
- **No more Home or Members tabs.** A tab shows only when it has something in it for visitors. Hero buttons and `#support`, `#members` and `#links` bring their section into view.
- **The owner can never pay on their own card or join their own tiers.** The buttons are disabled with a note, even in Preview. The server also refuses a support payment from the page's owner when their token is sent.
- **Removed:** the "thin.ly profile" and "// link-in-bio" labels, the ticker of claims ("Verified", "No dead links"), "all verified safe" and the loading screen's "curated · checked · safe". In their place is a calm divider.

**For the page's owner, on their own page**
- **The owner bar** replaces the top bar: ← Dashboard, the address (with "Private"), Saving… / Saved / the error with Try again, **Preview** (exactly what visitors see; `?view=public`), Share, **Page settings**, **+ New post**.
- **The hero:** click the name, bio, website or location to edit it in place. Enter or leaving the field saves, and Escape undoes. Errors show in plain words. A "+" edits the social links, a camera changes the photo, and **Colour** (on the cover since the cover photo came in) opens presets, the wheel and a hex field.
- **Page settings** (a drawer): the address, with an availability check and a warning that old links stop working; Public / Only you; and links to Earnings, Members and Plan & billing. The unused follower, follow and message switches are gone.
- **Posts:**
  - a **New post** tile;
  - a menu on each tile with its numbers and Edit, Share, Pin, Archive and Delete;
  - Drafts · Scheduled · Archived chips that open a list;
  - **+ New** and an edit button for highlights;
  - **Edit post** in the viewer.
  - The composer comes back to the page. `/posts` redirects there, and `?status=` opens a list.
- **Links:** each row as visitors see it, with pin, show or hide, rename, move and remove under it, plus **Add a link** from your own short links (up to 10). Hidden and paused links stay, faded.
- **Support:** **Edit card** turns the card into its editor in place: emoji, unit, price, quick picks, own amount, headline, goal, thank-you message, supporters wall, and show card. Each field saves when you leave it. Before payments are set up, the owner sees what's needed instead (set up payments, or switch the card on).
- **Membership:** **Edit tiers** opens the tier list (edit, retire, bring back, new), or "Make a tier" when there are none.
- **Earnings** keeps the money side; its card form became a summary with **Edit on your page**. **Members** keeps the members list; its tiers became read-only.
- **Retired:** the Edit profile screen (`ProfileEditor` and its files), the Your page screen (`PostsPage`), Publish/Republish (it only stamped a date), and the nav's "View my page" (now **Your page** for every creator).

**Backend**
- **Private pages:** the owner of a private page gets it in full, to edit it (`PublicPosts.visible_to?`). Visitors still get the placeholder. The page now says `is_public`.
- **`GET /api/v1/posts/lookup?codes=`:** the creator's own posts by code, with their numbers, for the tile menus.
- **Own card:** `profile_supports#create` returns 403 "That's your own page." for the owner.

**Checked**
- **Specs:** the full suite (2,369) passes, including new specs for the private page, the post lookup and refusing the owner's own payment.
- **Frontend:** type-check, lint (no new warnings), the build, and 132 unit tests (page sections, save queue, link order).
- **In the browser:**
  - Visitors on desktop: two columns and the sticky support column.
  - Visitors on a phone: the bottom bar and sheet, with no sideways scrolling.
  - The owner's page:
    - Preview leaves no owner controls on the page, and Join stays off;
    - the name, location and Escape all behave (a test location was saved and removed);
    - the tile menu shows its numbers, and Add a link and the settings drawer open;
    - "Your tiers" opens;
    - the card editor checks its fields in plain words. It was shown with a stubbed "payments ready" answer and saving blocked, because maria has no Stripe account.
  - `/posts?status=draft` lands on the page with the drafts list open.
  - Earnings and Members show their summaries.
- **Not checked:** a live card's "Edit card" on a real Stripe-ready account, and any payment. No real Stripe call was made.

### Cover photo (2026-11-27)

The owner asked for "a cover like on LinkedIn, with the photo on it" in place of the strip of four post photos.

**What visitors see**
- The hero card starts with one wide **cover photo**. The profile photo sits half on its lower edge, then the name and the rest.
- The cover is 128 px tall on phones and up to 264 px on wide screens. The photo fills it, and the creator decides which part shows.
- **Without a photo,** the cover is a calm wash of the page's own colour, with a soft light drifting across it. The light stays still for anyone who asks for less motion.
- The strip of post photos is gone. Posts stay in the Posts tab.

**What the owner does, on their page**
- **Buttons on the cover's top right:**
  - **Colour**, moved from the card's corner, because without a photo the cover is that colour;
  - **Add cover photo**, or once there is one, **Edit cover**: Upload a new photo · Move photo · Remove photo.
- **Uploading:** the chosen photo shows at once, with how far the upload has got. The page then goes straight to "Drag to move your photo", with Cancel and Save, the way LinkedIn opens its editor.
- **Moving the photo:**
  - drag it;
  - or use the arrow keys: small steps, bigger with Shift;
  - Enter saves, Escape cancels.
- **Photos waiting for a review:** a held photo isn't shown to visitors. The owner sees "waiting for a review", or "can't be shown on thin.ly" if it was removed.

**How it's built**
- **Same pipeline as post photos.** A cover is an ordinary creator-page photo (`media_assets`, §9), so it gets:
  - the same upload, straight to storage;
  - sizes up to 1440 px wide;
  - the blur and colour while it loads;
  - the safety check.
- **Storage:** `profiles.cover_media_asset_id`, a foreign key that empties itself if the photo is deleted. The photo's focal point is where it sits in the frame (CSS `object-position`).
- **Endpoints:**
  - `PUT /api/v1/profile/cover { media_id }`: only the owner's own photo, ready or held, not in a post and not members-only. The photo it replaces is deleted.
  - `DELETE /api/v1/profile/cover`: back to the colour; the photo is deleted.
  - Moving is `PATCH /api/v1/media/:id`, which cuts no grid tile for a cover.
- **Cleanup:** the daily job that deletes never-posted photos leaves covers alone.
- **What the page payload carries:**
  - for everyone: `cover_photo` (src, srcset, size, blur, colour, focal point), or null;
  - for the owner only: `cover_media_id` and `cover_photo_status`;
  - the private-page placeholder has no cover.
- **Removed:** the old `cover` array, `PublicPosts.cover` and `CoverStrip`.
- **In production,** covers require the same independent upload gate and checks as post photos (§9), even when creator posts are off.

**Checked**
- **Specs:** a new `profile_cover_spec`, which checks:
  - setting, replacing and removing a cover, and that the old photo is deleted;
  - refusing someone else's photo, one that isn't ready, one in a post and a members-only one;
  - held, then cleared, then removed;
  - moving the photo without cutting a tile;
  - the private placeholder.
  
  The cleanup job keeps covers. The full suite (2,376) passes.
- **Frontend:** type-check, lint, the build, and 137 unit tests, including the new `coverPosition` tests.
- **In the browser, on maria's page:**
  - upload, then drag and Save, then reload: the position stayed;
  - Move photo with the keys (Escape put it back; Enter saved);
  - Remove: back to the colour, and the photo was deleted;
  - Preview: no owner controls;
  - signed out: the cover, without the owner-only fields;
  - phones at 375 and 320 px: no sideways scrolling.
- **Found and fixed on the way:**
  - **The card body covered the cover's lower edge.** The profile photo's negative margin pulled the whole body up over it, so Save and Cancel couldn't be clicked. The body is now `display: flow-root`.
  - **"Move photo" was missing from the menu.** The menu decided it before the cover was measured. It now decides as the menu opens.

### Phase 4: Follow, likes, comments, feed (~2 weeks)

**Customers get:**
- Follow, with counts shown only if `show_followers` is on;
- likes (double-tap);
- comments with replies, creator pin and hide, and comment rules;
- a keyword filter, plus AI hiding of abusive comments, held for the creator to review;
- Saved;
- the fans' Following feed;
- the bell, a weekly email digest and push notifications.

**We build:**
- `follows`, `post_likes`, `post_saves`, `comments`.
- Notification fan-out in Sidekiq, batched so 1,000 likes make one notice.
- An ActionCable channel, authenticated by the JWT cookie, for live counts and the bell.
- Rate limits. The authorization matrix specs.

**Reused:** systemu.net's Follow, Like, Comment and Bookmark domain and its broadcast-job pattern.

**Done when:**
- the authorization matrix passes in full;
- a like feels instant (optimistic, < 100 ms) and rolls back cleanly on error;
- the feed query uses an index-only cursor scan (EXPLAIN checked in a spec);
- a new post from a creator with 50k followers reaches all their notifications in < 2 minutes.

### Phase 4 as built (2026-11-27)

The owner asked for "like, follow, unfollow, bookmark and comment on the posts of the creator, including answering on the comment from others", and chose:
- comments show straight away (the creator removes or blocks; anyone reports);
- this round also brings the bell, the Following feed, and emails for comments and replies.

**What visitors and fans get**
- **Follow / Following.**
  - It's the page's main button for visitors; Share steps back beside it.
  - A small Follow also sits beside the creator's name in an open post. Both share one state.
  - Under a mouse, "Following" reads "Unfollow".
  - The page's numbers are now Posts · Followers · Links · Clicks, wrapping onto two lines on small phones.
- **Like and Save** in the post viewer: Like · Comment · Share · QR … Save, in Instagram's order.
  - Double-tap or double-click the photo to like it, with a heart burst. It only ever likes.
  - "128 likes" or "Be the first to like this".
  - Grid tiles show likes and comments on hover.
  - Taps show at once. One request goes at a time and the last tap wins; a failure rolls back with a notice (`toggleQueue.ts`, unit-tested).
- **Comments and replies.**
  - Where they show: on desktop in the panel, between the caption and the buttons; on phones (and in the feed) in a sheet from "View all 12 comments".
  - Newest first, 20 at a time. One level of replies, as on Instagram: answering a reply joins the same thread and starts with "@name". Replies fold under "View 3 replies".
  - The creator's comments carry a "Creator" label. @names link to pages; web links stay plain text.
  - Up to 1,000 characters. Line breaks are kept; invisible spoofing characters are taken out.
  - The same comment twice within 10 minutes is refused.
  - "⋯" offers Delete (your own, replies and all), Report, and Block @name.
  - Signed out, the comment can still be written: Post opens the sign-in sheet, then posts it. On a phone the comments sheet steps aside for the sign-in sheet and comes back with the text kept.
- **Your corner** (`/following`): **Following** (new posts from creators you follow or are a member of, as cards you can like, save and comment on), **Saved**, and **Creators** (who you follow, with Unfollow; who you support; the people you blocked; "Email me about replies to my comments").
  - Fans reach it from "Following" in the page's top bar; creators from "Following & saved" in the account menu.

**What creators get**
- **Remove** anyone's comment on their posts: hidden from everyone, replies too, kept for the reports queue. They can also block its writer from the same menu.
- **Who can comment**, per post in the composer: Everyone · Supporters and members · Off.
  - "Supporters" means a paid support (signed in, or earlier as a guest with the same email) or a current membership.
  - Off hides the comments too.
- **Followers**: tapping the count on their own page lists who follows them (a follower's page is linked only when it's public). "Show how many people follow you" is back in Page settings.
- **The bell** in the app's sidebar (the phone's top bar), the owner bar and the page's top bar.
  - "Anna followed you" (once per follower, ever), "Anna and 41 others liked your post" (one notice per post, back on top and unread with each new like), "Anna commented: “…”", "maria replied to your comment: “…”".
  - It checks every minute while the tab is in view. Opening it marks everything read. Each notice opens the post at that comment (`?comment=`), with the thread unfolded and the comment marked.
- **Emails about comments and replies**: the first 5 minutes after a comment (so a burst arrives as one), then at most one an hour; nothing already read in the bell.
  - Off from Settings → Billing → Emails, from the corner (fans), or by the one-click stop link in the email (`/email/comments/:token`, RFC 8058).
- **Admins**: comments can be reported; "Remove the comment" in the reports queue takes one down.

**Blocking**, either way, now also removes follows, likes and comments between the two, and the notices between them. Saves stay. Unblocking doesn't bring them back. Each viewer is also spared the comments of anyone they blocked or who blocked them.

**How it's built**
- **Tables:** `follows`, `post_likes`, `post_saves`, `comments` (one level, `visible`/`removed`); `posts.likes_count`, `comments_count`, `saves_count`, `comments_mode`; `notifications.emailed_at`; `users.activity_email_due_at` and `activity_emailed_at`.
- **Rules:** one place, `PostEngagement`.
  - Interacting needs an account, a post this person can see (`PostAccess`), and no block between them and the creator.
  - The comment rule is open, sign_in, supporters, off, locked or closed. A block reads as "closed", so nobody learns they were blocked.
- **Counts:** `Engagement` inserts with `ON CONFLICT DO NOTHING` and moves a counter only when a row was really added or removed. `SocialCounts` re-counts from the rows after a removal, a block or a deleted account, and nightly for everything (`SocialCountsJob`, writing only rows that are off).
- **Endpoints:**
  - follow, like and save: `POST|DELETE` on `/api/v1/profiles/:handle/follow` and `…/posts/:code/like|save`;
  - comments: list, thread, replies and post under `…/posts/:code/comments`; `DELETE /api/v1/comments/:id`;
  - `/api/v1/profile/followers`, `/api/v1/feed`, `/api/v1/saved`, `/api/v1/notifications/unread`;
  - reports and blocks now take a `comment_id`.
- **Limits:** every write is per person (likes and saves 60 a minute, follows 30 a minute and 300 a day, comments 8 a minute and 200 a day), never from an API key, and never takes the person from the request.
- **Feed:** `EngagementBatch` and `VerifiedBadges` read memberships, blocks, supports and ticks once per page, so the feed costs the same queries for one creator or ten (a spec counts them).
- **Different from the plan:** no live updates (ActionCable) or phone push yet, no weekly digest, no AI hiding, and no "who liked" list. The keyword filter followed the same day: see "Hidden words" below.

**Checked**
- **Backend:** 62 new specs across follows, likes and saves, comments, feed and Saved, blocks and recounts, and the emails. They cover the authorization matrix and systemu.net's bugs #1, #2 and #6. The full suite (2,438) passes, and Brakeman reports nothing.
- **Frontend:** type-check, lint, 144 unit tests (`toggleQueue` among them) and the build.
- **In the browser**, as a signed-in visitor and as the creator:
  - follow; like, unlike and double-tap; save;
  - comment, then the creator replies, then a reply to that reply;
  - the bell on both sides, and its links to the comment;
  - delete your own; the creator's Remove and Block (the follow, the like and the comments go);
  - comments Off in the composer; the followers list; Preview with no owner controls;
  - the corner's three tabs, and the comments sheet in the feed;
  - signed out, Like opens the sign-in sheet;
  - phones at 375 and 320 px, with no sideways scrolling.
- **Fixed while testing:** a page-wide `inline-block` on links kept a follower's name and handle on one line; the comment box drew an empty scrollbar on some setups.

### Hidden words (2026-11-27)

The owner asked for "the hidden-words filter for comments next": the keyword filter from §11 and the Phase 4 plan, made the way Instagram's Hidden Words works.

**What creators get**
- **A list of words and phrases**, in Page settings → Comments → Hidden words.
  - Type one and press Enter, or paste several with commas between them. Remove one with its ×.
  - It saves at once, like everything on the page. Up to 200 entries, each up to 60 characters. Repeats are dropped, ignoring capitals and accents.
- **A new comment containing one is held** for the creator's review:
  - Its writer still sees it, as if it went through, count included, so they aren't tipped off. It just can't be replied to.
  - Everyone else doesn't see it, and it isn't counted.
  - Nobody hears about it: no notice to whoever it answers, no comment email.
  - The creator's own comments are never held.
- **Matching:**
  - Capitals and accents don't matter, nor do the usual tricks: digits for letters (P1NEAPPLE), letters spaced out (b.a.d, b a d) and letters stretched (baaad).
  - A word matches whole words only, plural included ("idiot" catches "idiots" but not "idiotic", and "ass" doesn't catch "class").
  - A phrase matches with any spaces or punctuation between its words ("free followers" catches "FREE-followers").
  - Emoji and symbols match anywhere.
- **Reviewing:**
  - The bell says "1 comment is waiting for your review". There's one such notice per page; it never quotes the comment, comes back unread with each new one, and goes once nothing is waiting.
  - It opens "Waiting for review", a sheet listing each held comment with the words that held it, its post and when, plus **Show** and **Remove**. The same list opens from Page settings, and, for one post, from the "1 comment is waiting for your review · Review" line above that post's comments.
  - Show puts the comment out for everyone and tells whoever it answers. Remove takes it down (kept for the reports queue).
  - The creator can also report a held comment or block its writer. Admins see "held by the creator's hidden words" on a report about one.
- New words apply to new comments; comments already there stay as they are.
- **Common offensive words** (added the same day, on the owner's "yes"): a switch above the list, "Hold common offensive words".
  - It's on for every page unless the creator switches it off.
  - It holds comments with slurs, threats, sexual harassment, or urging someone to hurt themselves, from thin.ly's list of 108 English words and phrases (`config/offensive_words.txt`). They match like a creator's own words, so "k.y.s" and "f*ck you" are caught.
  - Left out on purpose: everyday swearing ("this is fucking great" is praise) and words with ordinary meanings ("Scunthorpe", "the ugly duckling" and "kill your darlings" all show).
  - The review sheet says "Held as offensive language" rather than quoting it, and the bell says only "1 comment is waiting for your review".
  - One trade-off: "go die" also holds "go die-hard fans". The creator shows it with one click.
  - Checked: 5 more specs. They cover abuse caught however it's spelled, everyday words left alone, a tidy list where every entry catches itself, and the switch. The full suite is now 2,459. In the browser, Fiona's "Honestly just k.y.s" was held as offensive language, and the switch saves off and back on.

**How it's built**
- **Data:**
  - `profiles.hidden_words` (jsonb list, the owner's only) and `profiles.hide_offensive_comments` (default on);
  - `comments.status` "held", `comments.held_for` (which of the owner's words held it) and `comments.held_offensive`;
  - a partial index for the review list.
- **Matching:** `HiddenWords` normalizes NFKC with case folding, strips accents, joins spaced-out letters and squeezes stretched ones, and checks a second copy with digits read as letters. Words get Unicode word boundaries and an optional plural.
- **Holding and review:** `PostComments.create!` holds; `approve!` shows (counts, the reply notice); removing and deleting work on held comments too. `SocialNotices` sends the one grouped `comment.held` notice and clears it.
- **Endpoints:** `GET /api/v1/profile/held_comments?post=` and `POST /api/v1/comments/:id/approve`. The list is saved through `PATCH /api/v1/profile`. The owner's payloads carry `hidden_words` and `held_comments_count`, and a post's comments carry `held_count` for its owner.
- **Frontend:** `HiddenWordsSettings`, `HeldCommentsSheet`, and `hiddenWordsInput.ts` (unit-tested; the same tidying as the server).

**Checked**
- **Tests:** 16 new specs covering matching, the owner-only list and its limits, what the writer, others and the creator see, the notice, no emails, Show and Remove, and reports and blocks on held comments. The full suite (2,454) passes and Brakeman reports nothing. 6 new unit tests (150 in all), plus type-check, lint and build.
- **In the browser:**
  - maria added "pineapple, free followers, PINEAPPLE" and two were kept;
  - Fiona's "This needs P1NEAPPLE on top!" showed to her only;
  - maria's bell, Show (now public), a second one held for "free followers" from "FREE-followers", reviewed from the post's own line, and Remove;
  - the notice cleared itself;
  - the settings section on a 375 px phone.

### Phase 5: Shop and paid posts (~1.5 weeks)

**Customers get:**
- digital products (files);
- commissions (a request form with a price);
- **Pay to unlock** on single posts;
- **Supporter covers the fee**;
- discount codes;
- gift a membership.

**We build:**
- `products`, `orders`, `post_unlocks`.
- Checkout in payment mode on the connected account with `application_fee_amount`.
- Delivery through short-lived signed links. Receipts.

**Done when:**
- a test-mode purchase delivers its file in < 10 s;
- a full refund removes access;
- every paid file link expires.

### Phase 6: Discovery and growth (~2 weeks)

**Customers get:**
- **Explore:** categories, #tags, rising creators, most supported this week;
- search for creators and tags;
- **Instagram import:** bring your last 50 posts in one click (Instagram Business and Creator accounts, through Meta's *Instagram API with Instagram Login*);
- milestone cards ("100 supporters!") for stories;
- an embeddable **Support me** button for other sites;
- **your page on your own domain** (`sdemian.com` showing the page itself, not a redirect).

**We build:**
- `pg_trgm` search;
- an hourly trending-score job;
- the Instagram importer (OAuth, media fetch, then our photo pipeline);
- server-made share cards (libvips + SVG);
- the widget script;
- custom-domain routing for pages.

**Done when:**
- Explore pages are indexed;
- importing 50 posts takes < 2 minutes;
- invite-code sign-ups from pages show weekly in the sales cockpit.

### Phase 6 begun: #tags and search (2026-11-27)

The owner clicked #animation in a caption and nothing happened. They asked for a page of every post with that tag, and for search by tags or usernames. This is the "search for creators and tags" part of Phase 6, on `pg_trgm`; Explore, trending and the rest of Phase 6 are still to come.

**What people get** (no account needed):
- **#tags are links**, in captions and in comments. Each opens the tag's page.
- **A tag's page**, `/tags/<name>`:
  - "#animation", how many posts have it, and a grid of them, newest first, from every creator. Only posts anyone could already open turn up: published, on a public page with posts switched on.
  - A members-only post shows as its blur, as on the creator's page, and opens for its members.
  - On hover, a tile shows its likes, its comments and whose post it is.
  - 24 posts at a time, with more as you scroll.
  - **A post opens over the tag page**, at `/tags/<name>/@handle/p/<code>` (added the same day, on the owner's ask):
    - ←/→, or scrolling on a phone, step through the tag's posts, whoever made them. The next page loads as the end nears.
    - A link to a post that isn't among the loaded ones steps through its own creator's posts instead.
    - Each creator's name links to their page, with Follow beside it. There's no Follow beside your own name.
    - **Support this post** pays the post's own creator, as on their page: their ☕ and amounts, their goal, credited to the post. No account needed. On a phone, scrolling on into another creator's posts changes whom it pays with the post. On your own post the card shows but doesn't pay. A creator who isn't taking support has no button. (Added 2026-11-28, on the owner's ask.)
    - Closing it returns to the same place in the grid. Leaving for a creator's page and coming Back finds the grid as it was (kept for 5 minutes).
    - Shared, the address previews as the post and points at the post's own address.
  - A tag nobody has used yet says "No posts with #… yet". Something that can't be a tag ("not a tag") says so, with a way to search instead.
- **Search**, `/search`, from a magnifier beside the bell:
  - where it is: on creators' pages, in the app's sidebar (in the top bar on phones), and in the fan's corner;
  - **creators**, by name or @handle, as you type. The exact handle comes first, then handles that start with it, then names that contain it, then near misses. Better-followed pages come first among equals. Each shows the follower count, unless the creator hides it;
  - **tags**: the exact one first, then those starting with what's typed, then those containing it, with how many posts each has;
  - "#…" looks only for tags, and "@…" only for creators;
  - before anything is typed, **popular tags**: the 12 used most in the last 30 days, each with how many recent posts have it;
  - Enter goes to the best match. A "#newtag" nobody has used goes to that tag's empty page;
  - the address keeps what's typed (`?q=`), so Back comes back to it.
- **Never found:**
  - private pages;
  - fans' accounts (their pages are private);
  - anyone across a block, whichever side made it.
- **The top bar on narrow phones:** nothing in it wraps any more. Below 371 px, "Create your thin.ly" says "Sign up", so the wordmark, the magnifier, Sign in and the button fit on a 320 px phone.
- **Support from the Following feed** (2026-11-28, on the owner's ask): every post in someone's Following feed offers "Support this post" for its own creator, with the same card and sheet as on the creator's page. A members-only post they can't open has its Join link instead, as in the viewer.

**How it's built**
- **Migration `20261127235001_add_search_indexes`:**
  - enables the `pg_trgm` extension;
  - adds trigram GIN indexes on `lower(profiles.handle)`, on `lower(profiles.display_name)` and on `tags.name`.
- **`Discovery`:**
  - `posting_profiles` and `findable_posts` say what can be found, in SQL;
  - `search` (with `people` and `tags`), `popular_tags` and `tag_page`. The tag page pages by `(published_at, id)`, like a creator's grid.
- **`DiscoveryController`:** `GET /api/v1/search?q=` and `GET /api/v1/tags/:name?cursor=`, allowed 90 requests a minute per IP. Tiles come from `PostPresenter.tile`, with members' access worked out in one batch.
- **Frontend:**
  - `TagPage` and `SearchPage`, inside `DiscoveryShell` (the public top bar, sign-in sheet and footer);
  - `SearchButton`, and `searchQuery.ts` for tag links and where Enter goes (unit-tested);
  - `PostsSection`'s `Tile` is shared now, with an optional `by` line and address;
  - `richText` links the tags.
- **Posts by several creators in one viewer:**
  - `PostViewer` takes `authorOf` (whose each post is), `followFor`, `linkAuthors` and `onShow` (the tag page loads more from it). Its phone feed carries on as the list grows.
  - `useFollows` keeps one Follow per creator across all their posts, with toggleQueue's rules.
  - `useSignInGate` is the sign-in step for pages outside a creator's own.
  - A post's `viewer` now says `owner`, so your own posts show no Follow.
  - After stepping to another post, focus goes back into the viewer, so the arrow keys keep working after a tap (on creator pages too).
  - **Support:** with `supportAuthors`, the viewer asks for each post with `?with=support`, and the post brings its creator's card as `author.support`. That's `SupportPayments::PublicBlock.card`: the page's block without the supporters wall, or null when they aren't taking support. A creator's own page doesn't ask; it already has the card. The Support sheet now takes whom to pay, and whether it's your own post, from the post rather than the page. Before, on a phone, the sheet would have named the creator of the post that was opened, not the one scrolled to. `SupportCard` takes the narrower `SupportCardInfo` type.
  - **The Following feed:** `GET /api/v1/feed` sends every post's `author.support`. `PublicBlock.cards_for` reads the cards of all the page's creators at once, in the same few queries however many creators there are. `SupportPayments.live_pages` makes `live_page`'s checks for many profiles at once. The sheet is now `PostSupportSheet`, shared by the viewer and the feed. It moves focus to its Close button and gives it back on closing, and Esc closes it.
- **Rails:** it already serves the app for any page address. `PageMeta` now previews `/tags/<name>/@handle/p/<code>` as the post. `/tags/…` answers crawlers' `Accept: */*` the way `/@…` does; before, they got a 404.

**Checked**
- **Tests:** 8 request specs:
  - a tag's page across creators, newest first and a page at a time;
  - private pages, posts switched off and archived posts left out;
  - members-only blurs that open for members;
  - blocks, unused tags and names that aren't tags;
  - search by @handle and by name, with the exact handle first and fans and private pages never shown;
  - tags counted only from posts anyone can see;
  - popular tags, and the rate limit.

  For stepping through a tag's posts, a request spec that a post opened from a tag previews as the post, and a check that a post's `viewer` says `owner` for its creator.

  The full suite (2,468) passes and Brakeman reports nothing. To get there, `local_uploads_spec` now clears its user's avatar folder first. Rebuilding the test database restarts ids at 1, and old runs' avatar files in `tmp/uploads-test` made it fail.

  7 new unit tests (157 in all), plus type-check, lint and build.
- **In the browser:**
  - signed out: #animation and then #gameart from a caption; a post opened from the tag page and closed back onto it; Back and forward through the history;
  - search for "mar", "#game" (and Enter), "@dem", "art", a search with no matches, and a bare "#";
  - phones at 375 and 320 px, with no sideways scrolling;
  - signed in as maria: the sidebar's magnifier, and the search page's bell and Dashboard link;
  - stepping through a tag's posts:
    - from maria's post to demo's with → and with the arrow button, Follow kept across posts and then taken back, and the keys still working after a tap;
    - Esc back to the grid, and a direct link closing onto the tag page;
    - on a phone, scrolling across creators to "That's everything";
    - the next page fetched from inside the viewer, once per page. For this, the browser served #gameart one post a page and the grid's own loading was off;
    - signed out, Follow asking to sign in first;
    - a creator's own page, unchanged.

    One of demo's local posts carried #gameart for the test; its caption was put back after.
  - **Support on a tag's posts** (2026-11-28). Locally only demo is taking support (maria isn't):
    - demo's card on demo's posts, and no button on maria's, stepping both ways with the arrows;
    - on a phone, scrolling from maria's posts into demo's while the address still named maria: the card paid demo, credited to demo's post;
    - as demo, their own post's card showing but not paying;
    - signed out, the card opening with no account asked for;
    - Esc closing only the card;
    - demo's own page unchanged, and not asking for the card.

    For a list with both creators, the browser merged #gameart into #ceramics; nothing changed in the data. Nothing was paid: the pay button was never pressed, and the browser blocked any payment request during the checks.
  - **Tests for Support:** 2 request specs. The card comes with `?with=support` (the page's own block without the wall) and only when asked; it's null when the creator isn't taking support. The full suite (2,470) passes and Brakeman reports nothing. The unit tests (157), type-check, lint and build pass.
  - **Support in the Following feed** (2026-11-28):
    - 2 request specs. The feed's card equals the creator's own card, goal progress included, and it's null for a creator not taking support. The feed costs the same queries for one creator taking support as for five.
    - In the browser, maria followed demo for the check: five of demo's posts offered Support, and the members-only one showed its Join link. The sheet opened with demo's card, credited to the post. Esc closed it and gave focus back, and in the viewer the arrows still worked after it closed. maria unfollowed demo afterwards; following again had sent no second notice. Nothing was paid.
  - The creator's name in the Following feed no longer runs into the @handle.

**For production**
- The migration runs `CREATE EXTENSION pg_trgm`. On RDS, the master user can do this; a migration user without `rds_superuser` can't. In that case, create the extension once as the master user before deploying.
- The indexes are built without `CONCURRENTLY`. `profiles` and `tags` are small today, so this takes moments.

**Not yet**
- Explore and trending.
- Following a tag.
- Searching the words of captions.
- A tag page's own link preview (it shows thin.ly's), and adding tag pages to the sitemap.
- Coming back from Stripe after supporting from a tag page lands on the creator's page (with the thank-you), as it does from any post, not on the tag page.

### Posts calendar (2026-11-28)

The owner asked for a full calendar of past and scheduled posts, so a creator can see what went out and what's coming, a month at a time. As examples, they showed an events calendar with Month and Week views, and a calendar with an agenda of the coming days beside the month.

**What creators get**, at `/posts/calendar`. It opens from the Calendar chip above the grid on their page, and the sidebar keeps "Your page" lit there.
- **Month**, Monday to Sunday, with the days around the month dimmed:
  - each post sits on the day it went out, or goes out, as a small card: its photo, the time and the caption's first line;
  - a scheduled post has a dashed border and a clock, an archived one is faded, and members-only and pinned posts carry small marks;
  - each day shows two cards, then "+2 more", which opens that week;
  - today is ringed, and the 1st of a month names the month;
  - "+" on any day still to come plans a post for that day.
- **Week**: seven columns of bigger cards, with the photo, the caption and, once a post is out, its views, likes and comments. Each day still to come has "Plan" at the bottom.
- **Getting around:** ← and →, Today, and Month or Week. The address keeps the view and the day, so a reload or a shared link lands in the same place. Above the days, a line like "5 posted · 2 scheduled in November".
- **Clicking a post opens its details:** the photo, the caption and its numbers (views, link clicks, likes, comments, supporters and money earned). Then, by status:
  - posted: Open (on their page) and Edit post;
  - scheduled: change the day and time, Edit post, or Move to drafts;
  - archived: Put it back on your page, or Edit post.
- **Moving posts**, with a mouse, or on phones and tablets with a finger (added the same day, on the owner's ask):
  - With a mouse, drag it. With a finger, hold a scheduled post or a draft still for a moment until it lifts under the finger, then move it onto a day and let go. A swipe that moves straight away still scrolls the page.
  - While a post is lifted, the day under the finger lights up if it can take it. Near the top or bottom of the screen the page scrolls on its own, so a day out of sight can be reached.
  - On a phone, a post can land on a day in the month's grid, on a day's list, on the week's list, or on a day in Coming up.
  - A scheduled post keeps its time of day. On today, if that time has passed, it takes the next whole hour at least half an hour away. Days that are over don't take it.
  - A draft dropped on a day is scheduled for 9:00. On today, it takes the next whole hour at least half an hour away.
  - A toast says where it went ("Moved to Fri 4 Dec, 9:00."). If the server says no (a draft with no photo, say), the post goes back where it was and the toast says why.
- **Planning a post:** "+" or "Plan" opens the composer ready to schedule, with "Post it on" set to 9:00 that day. After scheduling, "See it on your calendar" goes back to that day.
- **Beside the calendar** (below it on screens narrower than 1,536 px):
  - **Coming up:** the next seven days, starting with Today and Tomorrow. Each lists its posts or says "Nothing planned. Plan a post".
  - **Drafts:** the eight newest, to drag onto a day, and a link to all of them.
- **On a phone:** the month shows each day with dots (violet for scheduled), and the picked day's posts are listed below it. The week is a list of days. Below the calendar, a line says how to move a post: "Drag…" with a mouse, "Hold…" with a finger.
- **Times are in the creator's own time zone.** Days are counted on the calendar, not as 24 hours, so a clock change doesn't move a post.

**How it's built**
- **`GET /api/v1/posts/calendar?from=&to=`** (`PostsController#calendar`):
  - It returns the creator's own posts that went out (published, or archived since, placed by `published_at`) or will go out (scheduled, placed by `scheduled_at`), oldest first, with each post's numbers.
  - It takes up to 45 days and 400 posts at a time, and costs the same queries for 2 posts as for 400.
  - `from` and `to` are the edges of the calendar's days in the creator's own time zone, so the server needs no time zone.
  - Drafts have no day; the calendar lists them from `GET /api/v1/posts?status=draft`.
- **`PostPresenter.calendar`:** id, code, status, `at`, the caption, the number of photos, members-only and pinned, the post's address, the first photo's grid cut (a signed address for a members-only post), and the numbers.
- **Moving and scheduling** go through the update the composer already uses (`PATCH /api/v1/posts/:id` with `status: "scheduled"` and `scheduled_at`), so the same rules hold: a time in the future, and photos that are ready.
- **Frontend:**
  - `PostCalendarPage`: the address, the requests, dragging and the summary line.
  - `components/posts/calendar/`:
    - `CalendarViews`: month, week, the phone's month, and day lists;
    - `CalendarPostCard`: the cards and rows. Each is a div with `role="button"`, because Firefox won't drag a button;
    - `useTouchDrag`: dragging with a finger, through pointer events. Holding still for 280 ms lifts the post; moving more than 8 px before then is a scroll.
      - A copy of the post follows the finger, and the day under it is found by `data-day`, which every day on screen carries.
      - The page scrolls near the top and bottom edges.
      - To stop the page scrolling under a lifted post, a `touchmove` listener on the document cancels it. It's added before any touch begins, because one added mid-touch can't cancel anything.
      - While a post is lifted, the browser's long-press menu is cancelled, and the click as the finger lifts is ignored.
      - A mouse (`pointer: fine`) keeps the browser's own dragging. Elsewhere nothing is `draggable`, so the two never compete.
    - `CalendarSide` (Coming up and Drafts), `PostDetails` and `calendarLabels`;
    - `calendarDates.ts`: the days, weeks, ranges and times. It has no imports, so its unit tests can load it directly.
  - The composer takes `?at=`, ignored unless it's at least five minutes away, and shows "See it on your calendar" after scheduling.
  - `OwnerPosts`' toolbar has the Calendar chip.

**Checked**
- **Tests:**
  - 5 request specs:
    - posts on the right days by status, with drafts, other creators' posts and posts outside the range's edges left out;
    - the same queries for 2 posts as for 12;
    - bad ranges refused: missing, backwards, over six weeks, or not a time;
    - a sign-in and posts switched on are required, and nobody else's posts show;
    - moving a post and scheduling a draft through the update, with a day that's gone and a draft with no photo refused with a reason.
  - 9 unit tests for the dates, run in New York's time zone, where the clocks go back on 1 November 2026. They cover a month's weeks, the range asked for, a week's days, posts by local day, the day in the address, the time a planned or moved post gets, and which times the address may carry.
  - With the feed's 2 Support specs, the full suite (2,477) passes and Brakeman reports nothing. The unit tests (166 in all), type-check, lint and build pass, and Rails serves the app at `/posts/calendar`.
  - For dragging with a finger, 1 more unit test, for how fast the page scrolls near its edges (167 in all). With the QR fix's spec, the full suite (2,478) passes, and RuboCop and Brakeman report nothing.
- **In the browser**, as maria:
  - the month with her five posts: two on the 27th and "+2 more", which opened that week; the summary line, Coming up and Drafts;
  - the week's columns with their numbers, and a post's details with its numbers, Open and Edit post;
  - Plan on a day still to come opened the composer set for 9:00 that day; days that are over had none;
  - the Calendar chip on her page;
  - on a phone (375 px): the month's dots, a picked day's list, and the week as a list, with no sideways scrolling.
- **Dragging**, checked with a scheduled post and a draft that existed only in the browser. maria has neither, and a real test post would have needed photos to delete afterwards.
  - A day that's over refused the post, and the day under it lit up.
  - The card moved at once, the update asked for 9:00 local time on the new day, and the toast said so.
  - The draft dropped on a day was scheduled for 9:00 and left the drafts.
  - In the post's details, a time too soon was refused with a reason, a new time moved it, and Move to drafts put it back.
  - Any change to a real post was blocked during these checks, and none was attempted.
- **Dragging with a finger**, in the browser's phone emulation (375 px, touch). The page sent itself touch pointer events, because the browser tool's own clicks are mouse clicks.
  - A quick swipe lifted nothing.
  - A held post lifted: its copy followed the finger and the original faded. Friday 4 December lit up under it, and letting go moved it there at 9:00 local time, with the toast.
  - A draft held at the bottom of the page and moved to the top edge scrolled the page up on its own, from 1,066 to 661 px in about 1.7 seconds. Thursday 3 December then lit up, and letting go scheduled the draft for 9:00 there.
  - A day that's over didn't light up and took nothing.
  - Back at desktop width, the mouse path still moved a post, and the hint switched back to "Drag…".
  - As before, the post and the draft existed only in the browser, and changes to real posts were blocked.
  - The browser only emulates touch below 768 px, so the tablet layout (the month's and week's cards, by finger) runs this same code but wasn't tried by finger. Neither was a real phone or tablet.

**Also fixed (2026-11-28)**
- After scheduling a post, its QR code was a broken image, and so was the QR code of a scheduled or archived post shared from the page's drawer. The QR address answered only for published posts. It now answers for any post whose link works: published, scheduled and archived. A draft still gets none.
  - The link already answers anyone who has it (a scheduled post's link redirects from the moment it's scheduled), so its QR code gives nothing more away.
  - The post itself stays out of sight until it goes out.
  - Covered by 1 request spec.

**Not yet**
- Moving a post that's already out to another day: it went out when it went out.
- Filters (only scheduled, or only members-only), and links or campaigns on the same calendar.
- Suggested times to post, from when the creator's audience is around.

### The cap on scheduled posts (2026-11-28)

The owner asked whether the free plan should limit scheduling, and agreed to a cap of 10 posts waiting at a time on Free, with no cap on paid plans.

Why a cap on the queue, not on posting:
- Posts are what make pages worth visiting, and what earns through the Support fee. Limiting posting would cost more than it brings in.
- This matches the market. Buffer's free plan keeps 10 scheduled posts per channel, and its paid plans have no cap. Meta's free scheduler limits how far ahead you can schedule (30 days), not how many posts.
- Illustration only, with assumed numbers: 20,000 Free creators, 3% hitting the cap each month and 20% of those upgrading to Creator is about $1,080 a month, roughly $13k a year. Modest. Its value is a fair upgrade moment for the creators who plan ahead; the Support fee ladder stays the bigger upsell.

**The rules**
- Free keeps 10 posts waiting to go out at once, and a place frees up as each goes out. Creator, Influencer and Business have no cap.
- These never count: posting now, drafts, and moving a post that's already waiting to another day or time.
- A downgrade leaves posts already scheduled where they are. Only new ones wait until the count is below 10.
- The server enforces the rule in one place, `PostComposer`. The composer, the calendar (dragging a draft onto a day) and the REST API keep to it, and so will the MCP post tools being built, which go through `PostComposer` too. Past the cap, the request is refused with a message saying what's still possible: "Free schedules up to 10 posts at a time, and you have 10 waiting to go out. Post this one now or keep it as a draft, or upgrade to Creator to schedule as many as you like."

**What creators see**
- **Composer:** while scheduling on Free, a line under "Post it on" says "You have 3 of 10 scheduled posts on Free." with a link to plans. At the cap, the line says what's still possible and links to upgrading, and Schedule waits.
- **Calendar:** from 7 waiting, a line shows the count. At 10 it says so, notes that posts already waiting can still move, and links to upgrading. A draft picked up at the cap shows that message, and no day lights up for it.
- **Plans page:** "10 scheduled posts at a time" on Free, and "Unlimited scheduled posts" on each paid plan.
- **Losing a paid plan:** "as many scheduled posts as you like (Free has 10 at a time)" is now among the perks listed in billing, in the cancellation offer and in failed-payment emails.

**How it's built**
- `PlanEntitlements`:
  - `scheduled_posts` in `LIMITS`: 10 on Free, `nil` (no cap) on paid plans;
  - `used(user, :scheduled_posts)` counts the profile's scheduled posts;
  - `allowed?`, `remaining` and `first_tier_with` now handle `nil`;
  - `scheduling_limit_message` writes the message.
- `PostComposer#move_to("scheduled")` checks the cap only for a post that isn't already waiting. Its error goes through the same path as every other composer error, inside the transaction, so nothing is half-saved.
- `GET /api/v1/current_user` adds `{ name: "scheduled_posts", limit, used }` to `plan.features`. ProtectedRoute already keeps the plan in a cookie, and the composer and calendar read the cap from there. The calendar counts what's waiting from its own data, so the count stays current as posts move.
- Frontend: `schedulingCap.ts` (no imports, unit-tested), used by `ComposerPage` and `PostCalendarPage`; the plans list in `Pricing.tsx`.

**Checked**
- 4 request specs:
  - the 11th post on Free refused with the message and nothing saved, and a draft refused too;
  - a waiting post still moves, posting now still works, and a place frees when one goes out;
  - no cap on Creator, with the perk listed;
  - after a downgrade, 12 waiting stay and a 13th is refused;
  - the app told the cap and the count, and `nil` on Influencer.
- 4 unit tests for the helper (171 in all), plus type-check, lint and build. RuboCop and Brakeman report nothing.
- The full suite ran 2,482 examples with 2 failures, neither from the cap:
  - `today_brief_spec` had a date problem. It pinned its clock to 26 November but dated a support "2 days ago" by the real clock, which fell outside its window from 09:00 UTC on 28 November. It now dates everything from its own clock, and it passes.
  - `media_pipeline_spec:56` failed now and then. The agents session found two causes: the test photo was different every run, and the spec searched the stored photos' bytes for "GPS", which compressed image data sometimes holds by chance. No location was ever kept. It fixed the spec; the details are under "AI agents can schedule posts", below. After that, the full suite passed with 2,520 examples and 0 failures, and the photo spec passed 5 runs out of 5.
- In the browser, as maria (on Free, 1 post waiting): the app received the cap. With the browser reporting 10 waiting, and changes to posts blocked:
  - the calendar's line at 10, at 7 and none at 6;
  - a draft picked up at the cap: the message, and no day took it;
  - a waiting post still taking a new day;
  - the composer from "Plan a post": the message, the link to plans, and Schedule waiting;
  - the plans page's lines.

**Not yet**
- A notice when a downgrade leaves more than 10 waiting. They stay; only new scheduling waits.

### AI agents can schedule posts (2026-11-28)

The owner asked whether the MCP server is ready for AI agents to schedule posts, and whether the REST API can. It wasn't. REST worked with a full-access API key, but nothing documented it and no spec tried a key on posts or photos. MCP had no post tools. Both work now, under the composer's rules.

**What an agent gets over MCP**
- Five tools:
  - `create_post`: links to the photos, a caption, alt text for each photo, and an optional `scheduled_at` with its time zone. Without a time, the post is a draft.
  - `reschedule_post`: moves a scheduled post to a new time, or schedules a draft.
  - `unschedule_post`: moves a post back to drafts. A post that's already out stays out.
  - `list_posts`: posts with one status, and their ids. Scheduled by default, soonest first.
  - `get_calendar`: what went out and what's coming, by day, up to 45 days at a time. Days are in a time zone the agent names (UTC by default).
- `create_post` requires a caption. Omit `photo_urls` or pass an empty list for a text-only post.
- A photo has to be ready before its post can be scheduled. `create_post` waits up to 25 seconds for its photos, then:
  - if they're ready, the post is scheduled, or saved as a draft when no time was given;
  - if they aren't, a post with a time is saved as a draft that schedules itself once they are. The reply says which happened.
  - A held photo makes the draft wait for its review. If the review allows the photo, the draft is scheduled; if it removes it, the draft stays a draft.
  - If the time comes first, a photo can't be used, or the plan's cap is full by then, the post stays in drafts. Its creator gets the "didn't go out" notice with the reason.
  - In the creator's list of drafts, such a post says "Goes out 3 Dec, 9:00 once its photos are ready".
- Errors are sentences an agent can pass on as they are: "Use an https:// link to the photo.", "Photo 2 couldn't be used: …", and the Free plan's message about scheduled posts, word for word.
- A read-only key sees only the tools that read in `tools/list`, and is refused the others.
- Each key can create up to 60 posts an hour, over MCP and REST together.

**What a developer gets over REST**
- `POST /api/v1/media` takes `{ url, alt_text }` as well as an upload. The server fetches the photo (202), the client asks `GET /api/v1/media/:id` until it's ready, then makes the post with `POST /api/v1/posts`.
- An `Idempotency-Key` header on `POST /api/v1/posts` and `POST /api/v1/media`:
  - a retry with the same key gets the first answer back, marked `Idempotent-Replayed: true`, and nothing new is made;
  - the same key with a different body is refused (422), and a retry while the first is still running gets 409;
  - keys belong to one person and one endpoint, and last a day. A request that failed keeps nothing, so it can be retried with the same key.
- `POST /api/v1/posts` takes up to 60 posts an hour from each API key, then answers 429 with `Retry-After`. The composer in the browser isn't counted.
- The Developers page shows how to schedule a post in three calls, lists the new MCP tools and the post and photo endpoints, and explains idempotency keys and the limit.

**Fetching a photo from a link** (`MediaImport`). The link comes from the caller, so the fetch is fenced in:
- https only, on the usual port, with no name or password in the link;
- the host is looked up first, and every address it has must be public. Private, loopback, link-local (cloud metadata), shared, multicast, documentation and reserved ranges are refused, for IPv4 and IPv6, including IPv4 addresses written inside IPv6 ones;
- the connection goes to the address that was checked, never through a proxy, so a second DNS answer can't send it anywhere else. The certificate is still checked against the host's name;
- redirects are followed by hand, at most 3, and each one is checked the same way;
- JPEG, PNG, WebP or HEIC only, told from the file's first bytes and refused as soon as they're wrong. Links don't take GIFs;
- at most 25 MB, from the declared size and while downloading. Connecting may take 5 seconds, each read 10, and the whole fetch 30;
- then the photo goes through the same pipeline as an upload: its sizes, its metadata stripped and the moderation check. It counts against the same 120 photos an hour as uploads.

**How it's built**
- `MediaImport`: the fetch. `MediaPipeline.sniff_bytes` reads the first bytes without a file.
- `PostFromLinks`: `create_post`'s steps. It brings the photos in, waits, and saves the post through `PostComposer`. When anything fails, it deletes the photos it brought in.
- `PendingSchedule`: the draft that schedules itself, kept in `posts.schedule_when_ready_at` (a new column).
  - `MediaProcessJob` and the held-photo review call it each time a photo is done. It schedules the post through `PostComposer`, so the composer's rules hold: a time to come, ready photos and the plan's cap.
  - When two photos finish at once, only one of them schedules the post.
  - `Post` clears the column once a post is no longer a draft.
- `IdempotentRequests` (a controller concern) and `IdempotencyKey`, a new `idempotency_keys` table. It stores the first answer for a day; old keys are cleared as new ones come in. A key that was cut off mid-request is free again after 2 minutes.
- `PostThrottle`: the per-key limit, on `RequestThrottle`.
- `Post.on_calendar`: the calendar's query, now used by both `PostsController#calendar` and `get_calendar`.
- `PostPresenter.studio` adds `schedule_when_ready_at`; `StudioPostCard` shows it.

**Checked**
- **Tests:** 38 new specs. The photo links are served by a stand-in for DNS and HTTP (`spec/support/photo_links.rb`), so no spec leaves the machine.
  - 11 for `MediaImport`:
    - it connects only to the checked address, with no proxy, the certificate checked and the time limits set;
    - the four photo types are told from their bytes; GIF and HTML are refused;
    - http, ftp, other ports and passwords in links are refused;
    - private addresses are refused before connecting, whether by name, written out, IPv6, IPv4 inside IPv6, NAT64, or one bad answer among good ones;
    - redirects: to another public host, followed; to http, to a private name or to the cloud metadata address, refused; a loop, stopped;
    - the size cap, whether declared or not; empty files and 404s;
    - timeouts, a bad certificate, a refused connection, and a download that drips past its deadline;
    - nothing is left behind when storing fails.
  - 14 for REST with API keys:
    - a full-access key lists, schedules, moves, unschedules and deletes posts, and handles photos;
    - a read-only key reads posts, the calendar and photos, and changes nothing (403);
    - a key reaches only its owner's posts;
    - end to end: a photo from a link is made ready and its post scheduled;
    - links that aren't public https photos are refused with the reason, including a redirect to a private address;
    - idempotency: a retry gets the first answer (even with the JSON in another order); a different body is refused; keys are separate per person; a failed request can be retried; 409 while the first runs, and a cut-off key is free after 2 minutes; keys last a day; photos, uploaded or from a link; keys over 255 characters;
    - the limit per key: 429 with `Retry-After`, while the key's other requests, its replays, other keys and the browser go on.
  - 13 for MCP:
    - `tools/list`, and the read-only list;
    - end to end with a full key: a photo link to a scheduled post, on the calendar and in `list_posts`, then published by the minute job;
    - drafts, with the photos in order;
    - a draft that schedules itself when slow photos finish; moved, or cancelled;
    - a held photo allowed (scheduled) or removed (a notice), and a time that comes first (a notice);
    - plain refusals that leave nothing behind;
    - the Free plan's message, word for word;
    - rescheduling and unscheduling, and posts that are out left alone;
    - the calendar by day in New York time, `list_posts` by status, bad ranges and time zones;
    - another creator's posts unreachable, a read-only key kept to reading, and the limit per key.
  - The full suite (2,520) passes, with the LevelCode hosts set as usual. Brakeman and RuboCop report nothing. The frontend's type-check, lint (no errors; no warnings in the changed files) and build pass.
- **In the browser**, as maria, the Developers page (served by its own Vite, against the shared local Rails): the new tools, the second "Or:" example, "Schedule a post", the notes and the endpoints. At 375 px nothing scrolls sideways.
- **Not tried:**
  - a real fetch from the internet: specs use the stand-in;
  - a real agent over MCP against the local server, because that needs an API key, and keys aren't made without the owner's say-so;
  - the "Goes out … once its photos are ready" line in the drafts list, because no local draft is waiting for its photos.

**Also fixed (2026-11-28):** `media_pipeline_spec`'s "keeps no location" example, which the scheduled-posts cap session saw fail now and then.
- The change to `media_pipeline.rb` wasn't the cause. Two things together were:
  - the test photo was different every run, because `-seed` came after `plasma:fractal` and so seeded nothing;
  - the example searched each stored WebP's bytes for "GPS", and compressed image data sometimes holds those three bytes by chance. Run alone, the example failed 2 times in 14. In 120 sample WebPs made the same way, the one match was inside the image data, in a file with no metadata at all.
- Now the seed comes first, so the photo is the same every run (also in the 12-megapixel example and in this work's two new specs). The example checks that no stored WebP has an EXIF or XMP chunk, which is where a WebP keeps metadata, and still checks EXIF with ImageMagick.
- The whole file then passed 10 runs out of 10, and the full suite (2,520) passed again.

**Not yet**
- `POST /api/v1/posts` takes photo ids, not links. Over REST, photos from links come in through `POST /api/v1/media` first.
- No idempotency key on MCP's `create_post`. The per-key limit caps what a retrying agent can make.
- No MCP tools for posts that are out: archiving, pinning, editing a caption.
- `SiteInspector` (the campaign planner's page reader) keeps its own, shorter list of blocked addresses. It could use `MediaImport`'s.

### Knowing when posts are late (2026-11-28)

The owner asked whether Sidekiq Pro would make background jobs more reliable. For posts it wouldn't change anything, so this adds an alert instead.

Why not Pro:
- Scheduled posts can't be lost. `PublishDuePostsJob` runs every minute and publishes every post that's due, reading from the database. A lost run, or Sidekiq down for an hour, only makes posts late.
- Pro ($99 a month) mainly rescues the jobs of a worker that died mid-job. That helps one-off jobs, like an email being sent at that moment, not posts.
- The real gap was that nothing watched Sidekiq between deploys. The load balancer's health check (`/up`) only asks whether the website starts, and `99_verify_sidekiq.sh` only checks during a deploy.

**The check:** `GET /up/jobs` (`JobsCheck`). The web servers answer it themselves, so it works while Sidekiq is down.
- It answers 200 `{"status":"ok"}` when both of these hold, and otherwise 503 `{"status":"behind"}`, with a `problem` in plain words for each one that doesn't:
  - **publisher:** Sidekiq finished `PublishDuePostsJob` in the last 5 minutes. Each run that finishes leaves a beat in Redis (`JobHeartbeat`, kept for a day). The beats stop when Sidekiq or Redis is down, when every worker is stuck, or when the publisher keeps failing.
  - **scheduled_posts:** no post is still scheduled more than 5 minutes past its time (read through the `index_posts_due` index).
- The 5 minutes leave room for a deploy, which stops Sidekiq for a minute or two.
- Like `/up`, it needs no sign-in. It names no one and only says how far behind things are. When Redis or the database can't be reached, it says so without giving their addresses. Replies are never cached (`no-store`).
- It isn't the load balancer's health check, on purpose: a stopped Sidekiq shouldn't take the website down with it.
- A beat that can't be written never stops publishing.

**To get alerts:** point an uptime monitor at `https://thin.ly/up/jobs`, checking every 5 minutes and alerting on anything but a 200. UptimeRobot's free plan does this and sends an email. None is set up yet; that's for the owner to do.

**Checks**
- 8 new specs: the check's five answers (on time, publisher late, no sign of the publisher, a post late, Redis unreachable), and the job's beats (one after each run, publishing carries on when Redis is out, no beat when a run fails).
- The local dev server, with Sidekiq stopped, answers 503 "No sign of Sidekiq running the post publisher in the last day." with `cache-control: no-store`.
- The full suite (2,528) passes, with the LevelCode hosts set as usual. RuboCop and Brakeman report nothing.

**Not yet**
- Only the publisher is watched. A backlog in the other queues (emails, link scans) doesn't show on its own.
- `.platform/hooks/predeploy/01_cleanup.sh` still runs `pkill -9` before Sidekiq's graceful stop. It probably misses the running worker, whose process title Sidekiq rewrites, but stopping gracefully first would be safer.

### Phase 7: Messages, community and video (~3 weeks)

**Customers get:**
- messages between a creator and their supporters and members (the creator decides who may write, and can charge for "ask me" messages);
- a members' group chat;
- polls;
- **short videos** (≤ 90 s) in posts;
- **24-hour moments** that can be kept as highlights;
- the page installable as an app, with push.

**We build:**
- `conversations` and `messages`, ported from systemu.net with ActionCable;
- a video pipeline (AWS Elemental MediaConvert to HLS + MP4 + poster frame; or Mux, see section 16);
- moments with expiry;
- PWA manifest, service worker and web push (VAPID).

**Done when:**
- a message arrives in < 1 s;
- video starts in < 1.5 s on 4G;
- moments disappear after 24 h unless kept.

---

## 8. Data model

All tables have `id`, timestamps and foreign keys with indexes. Counters are cached, and
reconciled nightly by a job.

| Table | Key columns | Notes |
|---|---|---|
| `posts` | `profile_id`, `user_id`, `code` (= its link's lookup code), `link_id`, `caption`, `audience` (`public`/`followers`/`supporters`/`members`/`paid`), `min_tier_id`, `price_cents`, `status` (`draft`/`scheduled`/`published`/`archived`), `published_at`, `scheduled_at`, `pinned_at`, `comments_mode`, `likes_count`, `comments_count`, `saves_count`, `supports_count`, `revenue_cents`, `deleted_at` | Index `(profile_id, status, published_at desc, id desc)` for the grid and the feed. |
| `post_media` | `post_id`, `kind` (`image`/`video`), `position`, `s3_key`, `width`, `height`, `crop` (jsonb: aspect, focal x/y), `blurhash`, `dominant_color`, `alt_text`, `duration_ms`, `bytes`, `status` (`uploaded`/`processing`/`ready`/`failed`/`held`), `moderation` (jsonb) | Variants are derived from `s3_key` by convention, so no extra rows. |
| `collections` / `collection_posts` | `profile_id`, `title`, `cover_media_id`, `position` / `collection_id`, `post_id`, `position` | Highlights. |
| `tags` / `post_tags` | `name` (unique, lowercase) / `post_id`, `tag_id` (unique pair) | `#\w+` extraction from systemu.net. |
| `follows` | `follower_id` (user), `profile_id`, `notify` | Unique `(follower_id, profile_id)`; updates `profiles.followers_count`. |
| `post_likes`, `post_saves` | `post_id`, `user_id` | Unique pair; `INSERT … ON CONFLICT DO NOTHING`. |
| `comments` | `post_id`, `user_id`, `parent_id` (one level), `body`, `status` (`visible`/`held`/`hidden`), `pinned_at`, `edited_at`, `deleted_at` | The creator's reply is pinned under the comment. |
| `membership_tiers` | `profile_id`, `name`, `price_cents`, `currency`, `interval` (`month`/`year`), `benefits` (jsonb), `welcome_note`, `stripe_product_id`, `stripe_price_id` (on the connected account), `position`, `active` | |
| `memberships` | `tier_id`, `profile_id`, `member_user_id`, `status` (`active`/`past_due`/`canceled`), `stripe_subscription_id`, `stripe_customer_id`, `current_period_end`, `started_at`, `canceled_at`, plus attribution (`click_id`, `link_id`, `link_campaign_id`, `campaign_channel_id`, `post_id`) | The same attribution columns as `supports`. |
| `products` / `orders` / `post_unlocks` | price, files (S3 keys), kind (`digital`/`commission`) / buyer, amount, fee, Stripe ids, status / `post_id`, `user_id`, `order_id` | |
| `notifications` | `recipient_id`, `actor_id`, `kind`, `subject` (polymorphic), `group_key`, `read_at` | Batched by `group_key` ("Anna and 41 others liked…"). |
| `conversations` / `messages` | as in systemu.net, plus `paid_cents`, `read_at` | Phase 7. |
| `reports` / `blocks` | `reporter_id`, `subject` (polymorphic), `reason`, `status`, `resolved_by` / `blocker_id`, `blocked_id` | |
| `post_daily_stats` | `post_id`, `date`, `views`, `unique_viewers`, `likes`, `saves`, `clicks`, `supports`, `revenue_cents` | Insights without a row per view. |

`supports` gains `post_id`. `users` gains `onboarding` (`creator`/`fan`).

---

## 9. Photos and videos: upload, process, deliver

**Native video implementation:** see [video posts](VIDEO_POSTS.md) for the current
limits, FFmpeg worker, production switch, review rules and deployment checks.
HLS and managed transcoding below remain future options.

1. **Upload.** The browser calls `POST /api/v1/media`; the S3 signature binds file size, type and the write-once condition.
   - Allowed types: JPEG, PNG, WebP, GIF, HEIC and MP4. Limits: 25 MB per photo, 100 MB per video.
   - The file goes **straight to S3** at a private key, `media/uploads/<token>`.
   - Then `POST /api/v1/media/:id/complete` queues processing.
2. **Process.** `MediaProcessJob` runs in Sidekiq with ImageMagick via MiniMagick:
   - rotate upright and **strip all metadata** (location included);
   - make widths 320, 640, 1080 and 1440 in WebP (AVIF later), plus the 4:5 grid crop at the chosen focal point;
   - compute the blurhash and dominant colour, and record the true width and height.
3. **Check before variants.** The optional Hive/Thorn Combined adapter needs enterprise onboarding. Signals create restricted cases without previews; an incomplete check prevents publication. Rekognition runs separately and ordinary review variants stay private until approved. See [launch requirements and incident response](deploy/creator-media/SAFETY.md).
4. **Deliver.** A `media.thin.ly` CloudFront distribution sits in front of the bucket.
   - Public sizes use immutable keys cached for a year.
   - Members-only and paid media need **CloudFront signed URLs** (one hour). Only the blurred preview is public.
5. **Delete.** Deleting a post removes the original and every size. A takedown also invalidates the CDN paths.
6. **Video** (phase 7). MediaConvert produces HLS + MP4 and a poster frame (or Mux, a decision in section 16). The same private and signed rules apply.

---

## 10. Money

- **Same model as Support today:** Stripe Connect Standard with direct charges. The creator is the merchant and owns payouts, refunds and disputes. thin.ly never holds a creator's money, and earns only the application fee.
- **The fee ladder applies to everything** (tips, memberships, paid posts, shop): Free 5% · Creator 3% · Influencer 2% · Business 0%. It's fixed on each payment row when the payment is made, as Support does today.
- **Which plan is cheapest for a creator,** by monthly income through thin.ly:

  | Monthly income | Cheapest plan | Why |
  |---|---|---|
  | under $450 | Free | 5% of $450 = $22.50 = $9 + 3% |
  | $450–$2,000 | Creator ($9) | $9 + 3% beats 5% above $450 |
  | $2,000–$3,500 | Influencer ($29) | $29 + 2% beats $9 + 3% above $2,000 |
  | over $3,500 | Business ($99) | 0% beats $29 + 2% above $3,500 |

  The Earnings page shows this to each creator in money ("On Creator you'd keep $31 more
  this month"). It's the most honest upgrade prompt there is.
- **Memberships:** products and prices live on the creator's account. Checkout runs in subscription mode with `application_fee_percent`. Members manage through a portal session on the creator's account.
- **Webhook guard:** Connect events never touch thin.ly plan logic. This gets a spec.
- **Tax:** creators stay merchant of record on their own Stripe accounts, so sales tax and VAT on members and shop sales are theirs; Stripe Tax is optional on their account. That's simpler for thin.ly but needs saying clearly in onboarding. A merchant-of-record model is a later decision (section 16).

---

## 11. Trust, safety, privacy and legal

- **Rules:** community guidelines; Terms with a user-content licence and prohibited content; 13+ to have an account; 18+ to sell; adult content not allowed (a decision in section 16).
- **Copyright:** a registered DMCA agent, takedown and counter-notice flows, and repeat-infringer handling.
- **Tools for people:**
  - **Report** on posts, comments, profiles and messages;
  - **Block**, which stops follows, comments, messages and likes;
  - comment rules per post;
  - a keyword filter;
  - AI hiding of abusive comments, held for the creator to review.
- **Tools for us:**
  - a moderation queue with an audit log;
  - Rekognition on uploads;
  - child-abuse hash matching and the NCMEC reporting runbook before launch;
  - rate limits on likes, comments, follows and messages.
- **Privacy:**
  - location data stripped from every photo;
  - private profiles (already built), with private posts never in Explore or search;
  - `show_followers` respected everywhere;
  - account export and delete cover posts, comments, likes and messages (GDPR/CCPA).
- **Security:**
  - authorization matrix specs on every endpoint;
  - no `user_id` from the client, ever (systemu.net bug #1);
  - signed media URLs;
  - Brakeman clean;
  - fuzz tests on upload types and sizes.

---

## 12. "Instagram-grade", made measurable

| Area | Bar |
|---|---|
| Speed | Public pages: LCP ≤ 1.8 s, INP ≤ 200 ms, CLS ≤ 0.05 at p75 on phones, measured from real visits. |
| Photos | Right size for each screen (`srcset`), modern formats, blur placeholder, true dimensions so nothing jumps, lazy below the fold, priority for the first row. |
| Touch and keys | Swipe and ←/→ in the carousel; double-tap to like; Esc closes; pull to refresh in the feed; skeletons, never spinners. |
| Instant feel | Optimistic like, save, follow and comment, with rollback and a toast on error. |
| Accessibility | Alt text on every photo; focus order and labels; reduced motion respected; contrast checked in light and dark. |
| Design | Bento tokens; at most seven things on a screen; phone first; dark mode. |
| Productivity | The keystroke-model targets in section 2, measured like the Links page (`links_klm.py`). |
| Reliability | Resumable uploads; idempotent webhooks; retried jobs; nothing lost on a refresh. |

---

## 13. Revenue math

**Model:** `creator_pages_model.py`. It sits on the same model as every earlier phase.
Re-running the chain reproduces the earlier results exactly: $1,133,050 before custom
domains and $1,200,228 with them. Every input is an assumption, named with the number
that will confirm or kill it.

| Scenario | ARR, month 12 | Change | ARR, month 24 | Change |
|---|---|---|---|---|
| With custom domains (today's plan) | **$1.200M** | | $2.438M | |
| + creator pages, as assumed | **$1.359M** | **+$159k** | $2.861M | +$422k |
| + creator pages, half the effect | $1.279M | +$79k | $2.645M | +$206k |

Where the "as assumed" +$159k at month 12 comes from:

| Lever | Change | Assumption | Measured by |
|---|---|---|---|
| CP1 Pages bring sign-ups | +$100k | +8% self-serve wins once posts ship, +5% more once Explore and Instagram import ship. Every page is an ad, like Linktree's footer. | Sign-ups carrying a creator's invite code (already tracked). |
| CP2 Fee-ladder upgrades | +$13k | +0.4%/month MRR expansion once memberships ship. Creators move up when the plan costs less than the fee it saves. | Upgrades within 30 days of a creator's first member. |
| CP3 Members keep creators | +$6k | Creators with members churn 40% less; 20% of payers have members by month 12. | Churn of payers with members versus without. |
| CP4 Recurring member fees | +$38k | 1,200 creators with members by month 12 × 18 members × $6/month = **$129,600/month paid to creators**. The blended fee is 2.47% because big earners sit on low-fee plans. | Member income and fees on the Earnings page. |

**Not in ARR:** one-time fees (tips on posts, shop, paid posts) add about **$3,500/month**
at month 12. The assumption is $1.10 of one-time income per $1 of member income.

**What it means for the $1M goal:**
- Creator pages lift month-12 recurring revenue about 13%, from $1.200M to $1.359M. The half-effect case still adds $79k.
- Year two matters more: +$422k at month 24, because member income compounds. Creators would be earning about $3.1M a year through thin.ly by then.
- Pages also give the two sales hires a story no link tool has: *"your page earns, and you see which post paid"*.

**The biggest number is the least certain.** CP1 (+$100k) depends on public pages turning
visitors into creators. Track invite-code sign-ups from pages weekly from phase 2. If
they're under 15 paid a month by month 3, move Instagram import and share cards earlier
and trim Explore.

---

## 14. Running costs

List prices as last known; check them before launch.

| Item | Estimate at month-12 scale |
|---|---|
| S3 storage (≈200k posts × ~8 MB originals + sizes ≈ 1.6 TB at ~$0.023/GB) | ≈ $40/month |
| CloudFront delivery (≈1M page views × ~1.2 MB ≈ 1.2 TB at ~$0.085/GB) | ≈ $100/month |
| Rekognition moderation (≈300k photos at ~$0.001) | ≈ $300/month |
| Video (phase 7: MediaConvert or Mux, storage, delivery) | Estimate before phase 7 ships |
| Email and push | Existing providers; cents per thousand |

That's roughly **$500–800 a month against about +$13k a month of new revenue**, so gross
margin stays where it is.

---

## 15. How each phase is built and checked

Each phase runs the same loop as the Links page and custom domains:

1. **Spec first:** routes, tables, authorization matrix and the "done when" list.
2. **Build:** backend in `/thin.ly`, frontend in `/onetime`, with no commits until you say so.
3. **Tests:**
   - request specs per endpoint, including the matrix;
   - Stripe webhook fixtures;
   - upload fuzzing (HEIC, PNG with transparency, huge photos, photos with GPS);
   - EXPLAIN checks for feed and grid queries;
   - the full suite, RuboCop, Brakeman, tsc, lint and build.
4. **Browser loop** as a creator, a fan, a member and a stranger, on desktop and phone, in light and dark. Every bug found is fixed and the loop runs again.
5. **Numbers:** the keystroke model for the creator tasks; Web Vitals for public pages; the revenue model updated with what was learned.
6. **Beta:** @sdemian and about ten creators. Measure for a week, then switch on for everyone.

Never in the local preview: real Stripe actions, real email to real people, or uploads to the
production bucket. Development keeps every upload on the local machine since 2026-11-27
(see the development note in phase 1).

---

## 16. Decisions for the owner

| # | Decision | Recommendation |
|---|---|---|
| 1 | **The name.** Keep "Systemu" as the codename, with plain words in the product (Posts, Members, Shop)? What should **systemu.net** do? | Codename yes. systemu.net points to **thin.ly/@sdemian** and its story now; it can become the front door to Explore once Explore has traffic. |
| 2 | **Adult content** | Not allowed: Stripe's restricted-business rules, app-store rules and moderation cost. |
| 3 | **Photo processing** | Sidekiq + libvips (simple, testable locally) rather than AWS on-the-fly Lambda resizing. Revisit if worker CPU becomes the bottleneck. |
| 4 | **Member tiers per plan** | Free 1 · Creator 3 · Influencer 10 · Business unlimited. Memberships stay on every plan, and the fee ladder does the upselling. |
| 5 | **Tax** | Creators stay merchant of record on their own Stripe accounts for v1. |
| 6 | **Who can send messages** | Supporters and members only, plus paid "ask me" messages. |
| 7 | **Order** | Memberships (phase 3) before likes and comments (phase 4). |
| 8 | **Video** | AWS MediaConvert (stays in AWS, cheaper at scale) rather than Mux (faster to build). Decide at phase 7. |
| 9 | **Heritage import** | Yes, if the old database or S3 bucket still has your own posts. Only your own content. |

---

## 17. Not in this plan

- Native iOS and Android apps (the installable web app comes first).
- Livestreaming.
- Ads in feeds.
- A ranked "For you" feed: v1 is newest first; ranking comes with real data.
- Creator collaborations.
- Automatic translation.
- Crypto.

---

## 18. The first page: @sdemian

The first page built on this is the owner's own, and it tells the true story:

- **"Since 2019 · systemu.net"**, a highlight with the original screenshots from the systemu.net README (landing, home, post page, my page, profile). If the old bucket or database can be recovered, it also holds the owner's original posts.
- **The story, in the owner's words:** built by hand in Rails in 2019 and shared with friends; taken offline because of the war; upgraded in 2024; reborn in 2026 as the social heart of thin.ly.
- **Support and Members:** *"Build thin.ly with me"*, with tiers that give early access to new features.
- **A demo page for sales.** The page every **Made with thin.ly** footer leads back to. Proof that a page made here can carry a real story.

Only the owner's own content and screenshots are used. No other systemu.net user's data is
imported without their consent.
