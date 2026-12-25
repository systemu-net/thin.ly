# Creator safety: launch gate and incident response

**Status: intake off pending staff coverage, protected storage, reporting
readiness and drills.** This is an operational draft for the safety lead and counsel
to approve, not evidence of compliance. No automatic report is filed.

## Before launch

1. Assign a named on-call lead and backup, trained for child safety and
   urgent threats. Require MFA, individual least-privilege accounts, logged
   access and a monitored, restricted pager. Establish an escalation path
   independent of app mail, Redis and Sidekiq. Confirm NCMEC ESP access using
   [NCMEC's provider instructions](https://report.cybertip.org/ispws/documentation/index.html#access).
   Use its test environment only for prearranged drills. **Never test on the
   live CyberTipline or use real abuse material.**
2. Obtain legal and privacy approval for the UGC licence, community rules,
   age/eligibility and abuse policies, appeals, vendor data processing and
   retention. Confirm the [DMCA agent designation](https://www.copyright.gov/dmca-directory/),
   published contact, notice/counter-notice process and repeat-infringer
   procedure. These are external launch requirements, not settings.
3. Choose exactly one mode. The [manual pilot](#phase-1-manual-pilot),
   [Rekognition-only founder pilot](#founder-pilot), [Creator Launch Mode](#creator-launch-mode) and
   [all-creator Rekognition mode](#all-creators-with-rekognition) do not use Hive.
   For `founder` (dual checks), the [hybrid pilot](#phase-2-hybrid-pilot)
   or `hive_combined`, obtain approval
   and an Enterprise **Combined** project for
   [Hive with Thorn](https://docs.thehive.ai/docs/csam-detection-combined-api)
   or implement and independently validate another approved provider.
   This adapter is **not** a direct PhotoDNA or Safer integration. Confirm
   the [synchronous v2 contract](https://docs.thehive.ai/reference/csam-detection-combined-api-reference)
   and appropriate thresholds with the provider. Disclose processing of the
   normalized, first-frame WebP (including member photos). Review coverage
   of multi-frame originals, transparency, ICC profiles and supported formats
   before sign-off. This is not scanning all frames, videos, avatars,
   brand-page files or shop downloads. Do not expand scope by assumption.
4. Provision a **separate** private versioned us-east-1 bucket with
   [S3 Object Lock](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock.html)
   and a dedicated customer-managed KMS key. No public access, browser
   CORS, CDN, automatic expiry, public links or general staff access. Block
   insecure transport. Audit data events and KMS use. Enforce writes only
   to `incidents/*`, with the exact CMK and a legal hold ON. For the worker
   SDK identity permit PutObject, PutObjectLegalHold (ON only) and
   GenerateDataKey only for that purpose. Explicitly deny application
   reads/decryption, deletion, hold removal and policy changes, including
   inherited grants. Verify effective permissions; use a separate restricted
   responder role for preservation and release under dual control. Protect
   DB metadata and backups too. Do not repurpose the creator bucket.
5. Keep the normal creator bucket private. Its CORS rule includes
   `If-None-Match`, Content-Type and x-amz-* for https://thin.ly (OPTIONS
   verified 2026-12-22). Verify a real browser PUT with the returned headers; it sets
   Content-Length for the file itself. Check [write-once semantics](https://docs.aws.amazon.com/AmazonS3/latest/userguide/conditional-writes.html)
   before completion, size mismatch refusal and signed reads. Never serve
   `media/uploads/` via a CDN. Do not expire pending originals. Inventory
   and reconcile stale originals, including PUTs replayed after removal.
6. Deploy the migration and new gate to **all** Rails and Sidekiq instances
   first. Old releases open photo intake on MEDIA_BUCKET alone. Drain old
   jobs, expire legacy upload targets, reconcile unreviewed assets and
   confirm cron is running. Keep MEDIA_UPLOADS_ENABLED unset or false.

## Configuration and drills

Use secrets management, not shell history, tickets, logs or source control.
Configure the web and worker consistently. Never paste keys into chat.

| Setting | Requirement |
| --- | --- |
| MEDIA_BUCKET / MEDIA_REGION / MEDIA_MODERATION | Dedicated normal bucket / us-east-1 / rekognition. Never off. |
| CHILD_SAFETY_PROVIDER | `founder_rekognition` or `founder` (one uploader), `manual_review` or `hybrid` (invitation only), `creator_launch` (all except reviewer), `creators_rekognition` or `hive_combined` (global); no automatic fallback |
| HIVE_CSA_PROJECT_ID / HIVE_CSA_API_KEY | Required for `founder`, `hybrid` and `hive_combined`. Exact approved Combined project and its secret |
| CHILD_SAFETY_EMAIL | Single monitored pager address. Founder modes and Creator Launch can default to the designated admin's verified account email. Test acknowledgment and escalation. |
| CHILD_SAFETY_ADMIN_IDS | Creator Launch: only the excluded reviewer. Otherwise at least two distinct, trained current admins by comma-separated numeric user ID. Confirm their individual alert addresses. Founder modes must include the founder. Restricts reviews and child reports, not vault access. |
| CHILD_SAFETY_FOUNDER_ID | Numeric user ID of the excluded reviewer in Creator Launch, or the only permitted uploader in founder pilots. |
| CHILD_SAFETY_ESCALATION_EMAIL | Optional in Creator Launch: separately controlled, monitored address for ID-only alerts about the reviewer. Does not grant account privileges or control upload eligibility. |
| CHILD_SAFETY_BUCKET / CHILD_SAFETY_KMS_KEY_ARN | Isolated vault and full us-east-1 CMK key ARN |
| CHILD_SAFETY_RUNBOOK_APPROVED | true only after documented organizational approval and drills |
| MEDIA_UPLOADS_ENABLED | true only at explicit launch. Covers, upload targets, completion, URL/MCP imports and queued processing share this global gate. |

- Run `bundle exec rails runner deploy/creator-media/check_safety.rb` on each
  production node. This checks settings, responders, schedule and outstanding
  transfers without sending any data. A green result is **not** permission
  to launch. The separate `check_moderation.rb` only tests Rekognition.
- In an isolated staging deployment running production code, verify the
  selected path with **benign** fixtures: clean, positive, service failure
  and malformed results. Never use public production as a test suite. A
  Hive child-safety signal has no preview, variants or ordinary override.
  In the pilot, use the Escalate action with a harmless fixture. Confirm one case,
  pager delivery, backup escalation, protected version, KMS and hold using
  the restricted responder identity. Test failed writes, email outage,
  deletion and worker restart. Confirm no alert includes media or URLs.
- Monitor pending cases, mail bounces, provider errors, jobs stuck in
  processing, retries/dead jobs, worker heartbeats and cron externally.
  `MediaSafetyCase.incomplete.count` must return to zero. A case incomplete
  for two minutes pauses intake; the recovery job retries every two minutes
  even during a pause. This does not replace independent paging. An SMTP
  acceptance timestamp is **not** acknowledgment or case resolution.
- Monitor the age and count of pending `MediaFileCleanup` rows without
  logging file keys. The same job retries them after lock contention or
  storage failures. Only the safety case may remove its original after
  preservation. Investigate a growing backlog; do not bulk-delete originals.
- Stage guest reports, takedowns, blocks, appeal, text posts, covers, public
  and member photos, locked reads, and rollbacks. Record approvers, test
  date, evidence location and next review in the restricted operations system.
  Start with opt-in text posts only after the non-media safety requirements.
  Memberships still need their own payments checks. Enabling creator flags
  does not enable photos. Post and cover uploads share the same access check.

## Phase 1: manual pilot

This is a limited rollout, not equivalent to matching known child-abuse
material. Rekognition supplies [moderation labels](https://docs.aws.amazon.com/rekognition/latest/dg/moderation-api.html),
not a clearance or a report. Complete the safeguards above except Hive enrollment.

1. Deploy the API, workers and review UI with `MEDIA_UPLOADS_ENABLED=false`.
   Set `CHILD_SAFETY_PROVIDER=manual_review`, `MEDIA_MODERATION=rekognition`
   and `MEDIA_REGION=us-east-1` everywhere. Confirm the separate vault,
   monitored contact, trained responders and approved runbook. Never mark
   approval just to pass preflight.
2. Confirm the creator's identity and current handle. Use the real handle
   instead of `examplecreator`. The grant is stored on the profile, follows
   a rename and cannot be enabled globally via `CREATOR_FEATURES`.
   Fans and accounts without posts enabled are ineligible.

   ```sh
   bin/rails "thinly:creator_pages:enable[examplecreator,photo_uploads]"
   bin/rails thinly:creator_pages:list
   bin/rails runner deploy/creator-media/check_safety.rb examplecreator
   ```

3. After staging drills and explicit sign-off, turn on `MEDIA_UPLOADS_ENABLED`
   for this mode on web and workers. Repeat preflight. Expect global intake
   disabled, the selected creator enabled. Check that a nonparticipant
   cannot obtain an upload target or import from a URL. Existing avatars,
   text posts and digital downloads are independent of this switch.
4. Under **Team > Reports > Photo review**, only a named responder other
   than the uploader can open a pilot preview. Every image waits, even
   without labels. Review the uncropped, normalized first frame, never
   download the raw original. Open again if the five-minute approval window
   expires. **Allow** makes a cover visible or a draft publishable (pending
   schedules can resume). **Remove** rejects and deletes ordinary violations.
   **Escalate** child-safety concerns instead of removing: the photo is
   blocked, review files are removed and the restricted case starts paging
   and preserving the original. Follow the response procedure below immediately.
5. Monitor the queue, including the oldest held photo. Originals may contain
   location data and remain private until review or deletion. Resolve holds
   within the approved retention window. Stop intake if coverage lapses.
   To revoke one grant, run
   `bin/rails "thinly:creator_pages:disable[examplecreator,photo_uploads]"`.
   Revocation or a global pause stops new pilot processing and approvals,
   not rejection, escalation, or incident recovery. It is not a takedown of
   existing approved media. Reconcile outstanding jobs and pilot holds
   before changing modes. **Do not use the global `hive_combined` mode for any pilot.**

## Creator Launch Mode

Only the founder can review flagged photos and videos. The founder cannot
upload post media or covers, even with old grants.
Text posts, existing published photos and the avatar uploader are
unchanged. Other creators with posts enabled need no personal grants or paid
plan. Fans and anonymous visitors cannot upload.

Deploy the report migration first. With uploads off on all web and worker
nodes, drain previous uploads and holds. Configure the normal storage,
evidence vault and recovery schedule above. For thin.ly account 1:

```dotenv
MEDIA_UPLOADS_ENABLED=false
CHILD_SAFETY_PROVIDER=creator_launch
CHILD_SAFETY_FOUNDER_ID=1
CHILD_SAFETY_ADMIN_IDS=1
MEDIA_REGION=us-east-1
MEDIA_MODERATION=rekognition
CREATOR_FEATURES=posts,members
```

1. Confirm account 1 is a trained admin with verified email. Verify the
   primary pager for other creators. `CHILD_SAFETY_ESCALATION_EMAIL` is
   optional for uploads. If configured, use an independent inbox for ID-only
   alerts about the reviewer. Never use an alias, shared mailbox or forward
   accessible by the reviewer. The app checks format and direct conflicts,
   not ownership. This contact needs no app admin account.

   Without a safe address, reports about the reviewer, **including urgent
   reports**, stay open without an email. The reviewer cannot see, count or
   resolve them. There is no fallback to the primary pager. Plan restricted
   triage outside the reviewer's account; configuring an inbox later does
   not notify it of earlier reports. Have authorized independent operations
   check open reports for the reviewer's stored `subject_user_id` and handle
   urgent cases immediately. Never give the subject access to that backlog.
2. Run `bin/rails runner deploy/creator-media/check_safety.rb` with the
   reviewer's handle, then with another creator's handle. Check the excluded
   ID, text-only policy, optional escalation warning and pending queue. In staging test
   both accounts, a cover, a members-only photo, rejected imports, service
   outages and report routing. Rekognition clears release for the intended
   audience only. No Hive matching runs (`not_run`); errors cannot release.
3. When [video uploads](../../VIDEO_POSTS.md) are enabled, all sampled
   frames must pass Rekognition for automatic approval. Sampling skips
   audio and can miss events between frames. A single flagged frame holds
   the entire video. Watch held videos in full with sound before approval.
   Review flags in **Admin Reports** using the designated
   account, not an API key. Only a private preview can authorize approval.
   Escalate suspected incidents under the response procedure below. Pause
   intake if coverage fails. Drain pending work **before** changing modes or
   reviewer IDs: held launch photos do not transfer to a different reviewer.
4. Only after drills and approval of this specific policy may you set
   `CHILD_SAFETY_RUNBOOK_APPROVED=true` and explicitly activate the master
   switch on every node. Recheck preflight for both accounts.

## All creators with Rekognition

This is a separate rollout, not an extension of a founder grant. Keep
`MEDIA_UPLOADS_ENABLED=false` on web and workers during setup. Apply the
report ownership migration before deploying the new code. Complete the
launch checklist and approve this specific policy: **no Hive matching**.

1. Select `CHILD_SAFETY_PROVIDER=creators_rekognition`, `MEDIA_MODERATION=rekognition`,
   `MEDIA_REGION=us-east-1` and include `posts` in `CREATOR_FEATURES`.
   Configure both buckets, the evidence key, a monitored `CHILD_SAFETY_EMAIL`
   and at least two independent trained admins with confirmed email addresses.
   Do not set the runbook approval based on configuration alone.
2. Run `bin/rails runner deploy/creator-media/check_safety.rb` on each node.
   In staging, test two ordinary creators without grants. No paid plan,
   badge, founder ID, email confirmation or personal photo grants are required
   to post. Fans and anonymous viewers cannot upload. Revoking a pilot grant
   does **not** disable an individual in this global mode.
3. A complete result without a policy flag releases the photo for its intended
   audience, not the post itself. Rekognition labels do not check against
   known abuse material; the matching decision is recorded as `not_run`.
   A flag holds the file privately for **Team > Reports > Photo review**.
   Incomplete results and provider errors block release and retry. Test
   failed scans, flagged covers, a members-only post and conflict routing.
4. Only after approval and drills, activate the master switch consistently
   across web and workers. Check the global and individual intake status.
   To pause, turn it off on every node and restart workers. Text posts stay
   available. Reconcile pending files, holds and upload targets before any
   provider switch; a new mode cannot release old queued files.

## Founder pilot

Only the designated admin can upload post photos and covers. Keep intake
off during setup. Both options require protected storage, reporting readiness,
external backup coverage, drills and approval for the selected policy.

- `founder_rekognition`: no Hive account or calls. AWS [moderation labels](https://docs.aws.amazon.com/rekognition/latest/dg/moderation-api.html)
  are **not** matching against known abuse material. The audit records
  `child_safety_decision: not_run`, never a match clearance. Only a complete
  Rekognition result with no policy flag can qualify for automatic release.
- `founder`: requires Hive Combined enrollment and clearance from both
  services. Missing credentials or an outage never select the other mode.
  To add Hive later, resolve holds, drain jobs, pause intake, expire upload
  targets and reconcile pending assets before switching all nodes together.
  Repeat staging drills with both providers. Queued photos cannot switch modes.

1. Verify the intended account in the production Rails console. Replace
   `examplecreator` with the current handle; use the **user ID**, not the
   profile ID. Never select the first admin by database order.

   ```ruby
   user = Profile.find_by_handle("examplecreator").user; nil
   puts [user.id, user.admin?, user.email_verified?].inspect
   ```

2. Choose exactly one provider on web and workers:

   - `CHILD_SAFETY_PROVIDER=founder`: set both `HIVE_CSA_PROJECT_ID` and
     `HIVE_CSA_API_KEY` for the approved Combined project.
   - `CHILD_SAFETY_PROVIDER=founder_rekognition`: explicitly omit matching.

   Then configure these shared settings in addition to the launch requirements:

   ```dotenv
   MEDIA_UPLOADS_ENABLED=false
   MEDIA_MODERATION=rekognition
   CHILD_SAFETY_FOUNDER_ID=<user-id>
   CHILD_SAFETY_ADMIN_IDS=<same-user-id>,<independent-admin-id>
   ```

   Leave `CHILD_SAFETY_EMAIL` unset to use the founder's verified account
   inbox for unrelated alerts. Confirm both responders' addresses, secure
   them with MFA and test delivery. Founder reports and incidents go directly
   to another named responder, never to the founder or a shared pager.
3. With posts enabled, grant both profile permissions and run preflight:

   ```sh
   bin/rails "thinly:creator_pages:enable[examplecreator,photo_uploads]"
   bin/rails "thinly:creator_pages:enable[examplecreator,photo_auto_approval]"
   bin/rails runner deploy/creator-media/check_safety.rb examplecreator
   ```

   Confirm preflight reports the intended checks, including "no Hive matching"
   for `founder_rekognition`. In staging, test a post and a cover, a flag,
   a provider failure, an incomplete result and an unauthorized second creator.
   Both grants must be present at upload and release for automatic approval.
   Failures and incomplete results must never release files. Only after
   sign-off, follow the Phase 1 activation and rollback steps without changing
   the selected mode. Global intake must remain disabled.
4. An ordinary flag stays private. The founder cannot
   preview or decide their own review. A second trained responder is
   required before intake. Leave `CHILD_SAFETY_FOUNDER_ID` unchanged.
   Use **Team > Reports >
   Photo review** as that reviewer. Adding a reviewer does not grant upload
   access or release any hold. Restricted signals go directly to the
   incident procedure and cannot be approved here.

## Phase 2: hybrid pilot

This mode adds automatic photo approval for selected creators without opening
global intake. It requires **both** Hive Combined and Rekognition. Continue
using Phase 1 if Hive is not enrolled. Never interpret an outage as clearance.

1. Complete the safeguards above, validate both providers in staging and
   compare earlier manual decisions with the recorded Rekognition flags.
   Document safety approval and the specific trusted creator accounts.
   Resolve outstanding reviews and drain jobs before switching modes. Pause
   intake on web and workers, expire outstanding upload targets and reconcile
   pending assets. Workers refuse to release photos from a different mode.
2. Deploy the gated web, workers and review UI with `MEDIA_UPLOADS_ENABLED=false`.
   Set `CHILD_SAFETY_PROVIDER=hybrid`, the approved Hive settings,
   `MEDIA_REGION=us-east-1` and `MEDIA_MODERATION=rekognition` consistently.
   Verify each creator's identity, then check the two grants and the
   **selected creator policy** on every node before authorizing intake:

   ```sh
   bin/rails "thinly:creator_pages:enable[examplecreator,photo_uploads]"
   bin/rails "thinly:creator_pages:enable[examplecreator,photo_auto_approval]"
   bin/rails runner deploy/creator-media/check_safety.rb examplecreator
   ```

   Both grants are per profile. Neither paid verification nor
   `CREATOR_FEATURES` conveys trust. Without the second grant, even clean
   photos still require a responder. Without the first, uploads are denied.
3. After staging drills and sign-off, enable intake as in Phase 1. Expect
   **global intake disabled** even when the selected creator can upload.
   Test post photos and covers, including one flagged photo in a carousel:

   | Result | Action |
   | --- | --- |
   | Trusted at upload and release, Hive clear, Rekognition OK | Ready without a reviewer. Respect the creator's draft, schedule, cover selection and audience. |
   | Ordinary flag from either check, or no auto-approval grant | Private responder review as in Phase 1. A single held photo blocks publication of the whole post. |
   | Child-safety signal | Restricted case, no variants or ordinary review. Follow the incident procedure immediately. |
   | Provider failure or incomplete result | No release. Monitor retries, provider health and the job backlog. |

4. To return one creator to human review, use
   `bin/rails "thinly:creator_pages:disable[examplecreator,photo_auto_approval]"`.
   Removing `photo_uploads` also removes auto-approval. Neither grants nor
   retries automatically release held photos. Existing published material
   requires a separate takedown. Keep the emergency pause and recovery
   procedures from Phase 1 in place.

## Respond immediately

Reports retain the author's user ID after content deletion. Subjects cannot
see, count or act on their own reports. For a report or media incident about
a named responder, the service sends only a reference to another named
responder's confirmed address or, in Creator Launch, the optional independent
contact. New reports about the launch reviewer do not enqueue email without
a safe destination (see above). Media incident alerts and already queued
alerts still fail if their independent recipient is unavailable. Monitor
retries and use the external escalation path immediately. Keep pager and
backup inboxes independent.
Legacy reports whose authors cannot be recovered are excluded from the app
queue. Check preflight and triage these through restricted operations.

1. Acknowledge the page in the restricted incident system. If not acknowledged
   within five minutes, escalate to backup and incident lead; escalate any
   immediate danger to appropriate emergency services without waiting.
   Record UTC times, case/report IDs, actors, decisions and actions. No
   screenshots, downloads, forwarding, email attachments or ticket copies.
2. For a **media case**, a restricted operator checks the case ID, alert,
   preservation and source-removal timestamps. No ordinary administrator
   may review or release it. For a **user report**, allowlisted admins use
   the restricted report queue; immediately assess the affected post,
   comment or profile, including suspected enticement or trafficking.
   A tip or model signal is not a legal determination. Obtain trained
   review without unnecessary exposure; do not delay required reporting.
3. Stop access and further distribution. For published material coordinate
   a preservation hold with the restricted responder **before destructive
   changes**. Remove the post/comment or restrict the page, suspend further
   activity as appropriate, revoke object access, purge cached copies and
   verify directly. Archiving prevents normal repost of that post but does
   not revoke already issued URLs or preserve published material. User
   reports do not automatically copy evidence; secure the relevant context
   separately. Do not alert the subject or disclose investigation details.
4. Under [18 USC 2258A](https://uscode.house.gov/us/usc/119-124/t18/s2258A/),
   where applicable, report covered apparent violations to NCMEC as soon as
   reasonably possible after obtaining actual knowledge of the relevant
   facts or circumstances. Use the approved ESP channel. Record receipt,
   completed submission time and external reference securely. Escalate any
   submission failure immediately. Do not assume the vendor reported for us.
5. Preserve reported material and reasonably accessible related context
   securely for **one year from completed submission**, extending for
   applicable holds. Follow counsel-approved access restrictions and current
   NIST CSF requirements. The vault's ON hold has no automatic expiry: track
   every version, including retries, in the restricted register. Set review
   dates for unreported or erroneous flags too. Only authorized custodians
   may release and dispose of data after review; record that action.
6. On any loss of coverage, provider, alerting or storage issue, set
   MEDIA_UPLOADS_ENABLED=false across web and workers. Leave credentials,
   bucket, queue and recovery job intact. Restrict outstanding signed PUTs
   at the storage layer if needed. Keep safety operations running, check for
   backlogs and rerun drills before resuming. Never roll back to an older
   ungated binary with the media bucket configured.
