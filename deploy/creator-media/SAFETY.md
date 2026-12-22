# Creator safety: launch gate and incident response

**Status: blocked pending enrollment, staff coverage, protected storage and
live drills.** This is an operational draft for the safety lead and counsel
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
3. Obtain approval and an Enterprise **Combined** project for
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
| CHILD_SAFETY_PROVIDER | hive_combined, only after approval |
| HIVE_CSA_PROJECT_ID / HIVE_CSA_API_KEY | Exact approved Combined project and its secret |
| CHILD_SAFETY_EMAIL | Single monitored pager address; test acknowledgment and escalation |
| CHILD_SAFETY_ADMIN_IDS | Comma-separated numeric IDs of at least two trained current admins. Restricts child reports, not vault access. |
| CHILD_SAFETY_BUCKET / CHILD_SAFETY_KMS_KEY_ARN | Isolated vault and full us-east-1 CMK key ARN |
| CHILD_SAFETY_RUNBOOK_APPROVED | true only after documented organizational approval and drills |
| MEDIA_UPLOADS_ENABLED | true only at explicit launch. Covers, upload targets, completion, URL/MCP imports and queued processing share this global gate. |

- Run `bundle exec rails runner deploy/creator-media/check_safety.rb` on each
  production node. This checks settings, responders, schedule and outstanding
  transfers without sending any data. A green result is **not** permission
  to launch. The separate `check_moderation.rb` only tests Rekognition.
- In an isolated staging deployment running production code, verify the
  approved provider's **benign** fixtures: clean, positive, service failure
  and malformed results. Never use public production as a test suite. A
  positive has no preview, variants or ordinary override. Confirm one case,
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
  does not enable photos. Enabling photos applies to covers globally too.

## Respond immediately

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
