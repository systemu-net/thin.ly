# Protected handles and organization claims

## What is protected

The blue plus is Premium, not evidence of identity. Only an approved, unexpired
claim for the exact profile and canonical handle enables the gold organization
check. Payment, administrator status and a matching work email alone never grant it.

- System names in Profile::CORE_RESERVED_HANDLES and config/reserved_handles.txt
  cannot be acquired through a claim. Keep them out of the organization registry.
- config/protected_brands.yml is the reviewed registry. Only the five entries in
  organizations accept claims initially: Microsoft, Cisco, Oracle, Meta and Anthropic.
  Aliases route to the canonical handle; they cannot be claimed separately.
- Strict names also protect normalized punctuation, common digit substitutions,
  numbered variants, authority terms and separated region codes. Ambiguous names
  have narrower protection. Ordinary references such as microsoft-fans and
  learning-microsoft-excel are not, on their own, evidence of impersonation.
- HandlePolicy runs for availability checks, signup, automatic naming and changes.
  It does not rename legacy matches or block unrelated edits. Lookalikes and
  display names are review signals, not grounds for automatic removal.
- This applies to profile handles. It does not grant related short codes, custom
  domains, product names, regional handles or employee accounts.

## Applicant

1. From the handle field, follow the protected-name link or open
   /settings/brand-claims. Use a creator account on the exact organization
   email domain. If needed, choose **Email me a verification link** and use
   the thin.ly sign-in email. No mail is sent just by opening the page.
2. Start a claim for the canonical handle. Approval will rename this account's
   existing profile, not transfer another user's profile or data. Old direct
   /@handle URLs are not redirects. Existing generated post and shop links
   retain their short codes, and their destinations follow the new handle.
3. Within seven days have the domain administrator add the displayed TXT
   record. The full name is _thinly-brand.<domain>; some DNS interfaces
   append the domain automatically. Use the exact value for this application.
4. Select **Verify DNS**. Leave the record in place until a decision. Review
   has a 14-day deadline. Approval checks the record again. Refresh to check
   the result. Pending applications can be cancelled.
5. Approval lasts a year. In the last 30 days, select **Start renewal** to
   submit fresh proof and get a new review without interrupting the current
   approval. Complete it before expiry. Rejection of a renewal does not
   revoke the original term. No automatic renewal or reminder email is sent.

## Staff review

Open **Reports > Brand claims** (/admin/brand-claims) with an admin account.
A different administrator must review their own organization's application.
A work mailbox proves access to that mailbox, DNS proves domain control,
and neither establishes authority to speak for the organization.

1. Match the public organization, canonical name, and corporate domain to
   independent, official sources. Do not rely on links supplied by the applicant.
2. Confirm the named applicant's authority through an independently sourced
   organization contact. Review the current profile, destinations, and account
   ownership arrangements. Require organizational access controls and a
   recovery contact before approval. If authorization is unclear, do not approve.
3. Record the date, basis and internal case reference in the required staff
   note. Do not paste personal documents, DNS values, passwords, or tokens.
   Approve or reject. The application cannot displace an occupied handle.
4. For a complaint, use the existing impersonation report queue. Review
   disclosure, similar display names and authority claims in context. Offer
   a correction or an independent second review before a disputed assignment.
   Never transfer posts, followers or earnings. Escalate contested ownership
   for manual resolution outside this flow.
5. **Revoke** removes the badge and replaces the protected address with a
   neutral handle. An email change also withdraws the application or approval.
   A lapsed badge stops showing at expiry; the hourly BrandClaimExpiryJob
   releases lapsed addresses. Claim events record actor, state and note,
   and are deleted with the profile. They are not a permanent compliance archive.

## Rollout

1. Run the migrations before enabling the new code. Deploy Rails and restart
   workers with the new schedule (default queue, minute 17 each hour). Deploy
   the matching onetime frontend. Without the UI update, old clients can
   still label Premium as verified; the API remains authoritative.
2. Run **bin/rails thinly:brand_protection:audit** for read-only counts. For
   restricted staff review, **FORMAT=jsonl bin/rails thinly:brand_protection:audit**
   emits only profile ID, matched brand and rule. Treat output as sensitive.
   Results include legitimate holders; review rather than bulk-renaming.
3. Before opening claims in production, verify mail delivery, Redis throttling,
   DNS resolver access, administrator access and reviewer coverage. Exercise
   approval, rejection, renewal, revocation and support escalation in staging
   with an organization and domain you control. Do not test on a real brand.
4. To enroll a brand, independently check the corporate domain, remove the
   corresponding protected-only entry if present, and add a canonical entry
   with reviewed aliases. Never use shared consumer email domains. Cross-check
   all aliases against platform reservations. Review the change in a PR, run
   the handle and claim specs, and restart the app to reload the registry.
   Resolve any active claim before removing its entry or changing domains.
5. On rollback, pause decisions and preserve the claims and event tables.
   Do not roll back to a version that accepts protected handles without
   reviewing active assignments first.

DNS is checked on submission and approval, not continuously. The read-only
audit is manual. Neither is a substitute for a staffed reporting process.
