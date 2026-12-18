---
status: pending
priority: p3
issue_id: "740"
tags: [notifications, email, observability, backend]
dependencies: []
---

# Send tracked email through Resend's API so its events link back

## Problem

Resend webhook events never link to their `EmailNotification`, so no tracked
email ever gets `delivered_at`, `bounced_at` or `complained_at`. The prod read
of 2026-12-18 (todo 733) settled why: Resend over SMTP does not send back our
Message-ID, and the SMTP path never learns Resend's own email id.

## Findings

Read-only prod read, 2026-12-18 (todo 733, owner-approved), after one real
forum reply email:

- Both new events (`email.sent`, `email.delivered`) carry a `data.message_id`
  in Amazon SES's form (`<…@email.amazonses.com>`, 82 characters), not ours
  (`<hpmd.{uuid}@houseplant-md.com>`, `EmailService._message_id`). Resend sends
  through SES, and SES sets its own Message-ID.
- All 11 `EmailNotification` rows have an empty `provider_email_id`: the
  Django SMTP backend gives no Resend email id back.
- So `_find_notification` (`backend/apps/core/email_feedback.py`) can match on
  neither key: 0 events linked.
- Resend's SMTP docs offer custom headers and `Resend-Idempotency-Key`, but no
  way to set tags. Tags set on an API send come back in every webhook event as
  `data.tags` (Resend docs, `email.sent` / `email.delivered` payloads).

## Proposed Solutions

### Option 1: Send tracked email through Resend's HTTP API (recommended)

Tracked sends (those with an `EmailNotification` row, in
`backend/apps/core/services/email_service.py`) go through `POST /emails`
instead of SMTP:

- store the returned `id` in `EmailNotification.provider_email_id`, which the
  webhook already matches on (`data.email_id`);
- attach a tag carrying the notification's uuid, and match on `data.tags` too,
  so an event that arrives before the send call returns still links;
- keep our `Message-ID`, `List-Unsubscribe` and `List-Unsubscribe-Post`
  headers (the API takes `headers`).

Hypothesis, not verified: Resend's SMTP password is itself a Resend API key, so
the key already on Railway (`EMAIL_HOST_PASSWORD`) may work for the API if it
has sending access. A separate `RESEND_API_KEY` declared `preserve()` in
`.railway/railway.ts` is cleaner.

### Option 2: Read the id from the SMTP reply

If Resend's SMTP server returns its email id in the final `250` reply, a
custom SMTP backend could capture it. Not documented by Resend; would need a
test send to check, and Django's backend discards the reply.

## Recommended Action

Option 1. Settle the API key question with the owner before writing code.

## Technical Details

- Send path: `EmailService` (`EmailMultiAlternatives(...).send()`), settings
  `EMAIL_BACKEND` / `EMAIL_HOST*`.
- Matching: `_find_notification` and `parse_event` in
  `backend/apps/core/email_feedback.py`; `parse_event` does not read
  `data.tags` yet.
- Untracked mail (`send_mail` in `EmailService`) can stay on SMTP.

## Acceptance Criteria

- [ ] Tracked email is sent through Resend's API, and its returned id is stored
  in `EmailNotification.provider_email_id` (test)
- [ ] A webhook event is linked by `data.email_id` or by the uuid tag (tests for
  both, and for an event that arrives before the id is stored)
- [ ] Our `Message-ID` and `List-Unsubscribe` headers still go out (test)
- [ ] An API failure marks the notification failed, as an SMTP failure does
  (test)
- [ ] Todo 733's prod check then passes

## Work Log

### 2026-12-18 - Filed

- Filed from todo 733's prod read on the owner's decision of 2026-12-18:
  "Yes, record the findings and file the new todo". This is 726's Option 2.
