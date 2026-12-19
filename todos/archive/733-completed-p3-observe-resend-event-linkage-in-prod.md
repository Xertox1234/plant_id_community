---
status: completed
priority: p3
issue_id: "733"
tags: [notifications, email, observability, backend]
dependencies: ["726", "740"]
---

# Observe Resend event linkage in production

## Problem

Todo 726 shipped step 1: each Resend webhook event now stores its
`data.message_id` (`EmailProviderEvent.message_id`, migration 0010). Whether
that is enough to link a forum email's events to its `EmailNotification` can
only be seen in production, with a real forum email and an owner-approved
read-only prod read. These two checks moved here from 726 on 2026-11-22 so
step 1 could merge (owner decision 2026-11-22).

## Carried over from todo 726

Todo 726 is archived with step 1 only. Its remaining steps live here:

- Read what form the stored `message_id` takes and fix the matching in
  `apps/core/email_feedback.py` to it. If Resend returns nothing usable, fall
  back to 726's Option 2 (send tracked mail through Resend's API).
- Check whether Resend ever sends `email.suppressed`; prod has recorded only
  `suppression.added`, which the code stores and ignores.
- A stored `redacted:recipient` means the id quoted a recipient address and
  was dropped; blank means Resend sent none.

## Acceptance Criteria

- [x] A forum email's Resend events link to its `EmailNotification` and set its
  `delivered_at` / `bounced_at` (observed in production, dated)
- [x] A baseline re-read records `delivered_at − sent_at` p50/p90 over a stated
  window in `docs/operations/notification-baseline.md`

## Work Log

### 2026-11-22 - Filed

- Re-pointed from todo 726 (sweep run 2026-11-22-1957) on the owner's decision of
  2026-11-22: "Yes, re-point to 733". After 726 deploys, send one forum email, then
  read the stored `message_id` shape and the event-to-notification links in prod.

### 2026-12-18 - Prod read: Resend does not echo our Message-ID

- Read-only, counts-and-shapes-only read on production (owner-approved
  2026-12-18, `railway ssh … manage.py shell`, run by Claude), after the owner
  sent one real forum reply email. No ids, addresses or subjects were printed.
- 11 `EmailProviderEvent` rows (2 since 2026-11-23: one `email.sent`, one
  `email.delivered`); 11 `EmailNotification` rows (1 since 2026-11-23), all
  `sent`, none with a `provider_email_id`.
- The 2 new events' `message_id` is Amazon SES's (`<…@email.amazonses.com>`,
  82 characters), not ours (`<hpmd.…@houseplant-md.com>`); the 9 older ones
  are blank (stored before 726). 0 events linked; 0 stored ids equal a
  notification Message-ID; `delivered_at − sent_at` has n = 0.
- `email.suppressed`: 0 ever; Resend sent only `suppression.added`.
- So the first carried-over step's answer is "nothing usable": the fix is
  726's Option 2, filed as todo 740 (owner decision 2026-12-18). Both criteria
  stay open until 740 ships; then this read is run again.

### 2026-12-18 - Re-read after todo 740: linked; completed

- Read-only, counts-only read on production (owner-approved 2026-12-18, run by
  Claude), after PR #1502 deployed and the owner's forum reply was delivered.
  No ids, addresses or subjects were printed.
- Since the deploy (01:56 UTC 2026-12-19): 6 `EmailNotification` rows, 2
  `delivered` with Resend's email id and 4 `failed` (wrong key, 401, before the
  owner corrected it); 4 events (2 `email.sent`, 2 `email.delivered`), the 2
  delivered events linked to their rows.
- `delivered_at − sent_at`: n = 2, 0.82 s and 0.92 s (p50 ≈ 0.87 s; too few
  for a p90), window 2026-12-19 01:56 to 02:50 UTC. Recorded in
  `docs/operations/notification-baseline.md`, "Event linkage through the API
  (2026-12-18)".
