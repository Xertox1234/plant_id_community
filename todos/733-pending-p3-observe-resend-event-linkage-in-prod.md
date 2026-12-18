---
status: pending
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

- [ ] A forum email's Resend events link to its `EmailNotification` and set its
  `delivered_at` / `bounced_at` (observed in production, dated)
- [ ] A baseline re-read records `delivered_at − sent_at` p50/p90 over a stated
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
