---
status: completed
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

- [x] Tracked email is sent through Resend's API, and its returned id is stored
  in `EmailNotification.provider_email_id` (test)
- [x] A webhook event is linked by `data.email_id` or by the uuid tag (tests for
  both, and for an event that arrives before the id is stored)
- [x] Our `Message-ID` and `List-Unsubscribe` headers still go out (test)
- [x] An API failure marks the notification failed, as an SMTP failure does
  (test)
- [x] `RESEND_API_KEY` is set on Railway (owner) and declared `preserve()` in
  `.railway/railway.ts`
- [x] Todo 733's prod check then passes

## Work Log

### 2026-12-18 - Filed

- Filed from todo 733's prod read on the owner's decision of 2026-12-18:
  "Yes, record the findings and file the new todo". This is 726's Option 2.

### 2026-12-18 - Built behind RESEND_API_KEY

- Owner decision 2026-12-18: a separate `RESEND_API_KEY` (a sending key made in
  Resend), not the SMTP password.
- `apps/core/resend_api.py` posts one message to `POST /emails` with
  `requests` (already a dependency), an `Idempotency-Key` of `hpmd-<uuid>`, and
  the tag `hpmd_notification=<uuid hex>`. It never logs; a failure is raised
  with the HTTP status and Resend's error name only.
- `EmailService.send_email` takes that path while the key is set and the send
  has no attachments (no caller passes any). Unset, everything is as before:
  SMTP, the test outbox, and the key is forced empty under test runs.
- Row lifecycle on the API path: written `pending` before the request, then
  `sent` with the email id, or `failed` with `resend_api status=<n> name=<x>`.
  Neither update lowers a status the webhook already raised. This differs from
  SMTP, where a failed send writes no row; the criterion's "as an SMTP failure
  does" is read as "the same outbox outcome".
- Outcomes: 422 is PERMANENT unless the name is `invalid_from_address`; no
  response, 400/401/403, 429 and 5xx are TRANSIENT, the SMTP policy's lean
  toward retrying relay and account faults. From Resend's error docs, not yet
  checked against a real refusal.
- The mailer's suppression backstop still runs first
  (`filter_suppressed_messages`).
- Webhook: `parse_event` reads `data.tags` (object, or a name/value list) and
  ignores any other shape; `_find_notification` tries the Message-ID, then the
  email id, then the tag. `link_recorded_events` links events recorded before
  the id was stored.
- Tests: `apps/core/tests/test_resend_api_send.py`, 29 passing. Removing the
  pending-only guard on the sent update, or the `link_recorded_events` call,
  fails one test each (checked by hand, files restored).
- Not declared in `.railway/railway.ts` yet: the file declares a variable only
  after it is set on Railway. Left open: the owner sets the key, it is
  declared, then the 733 re-read.

### 2026-12-18 - Key set on Railway

- The owner set `RESEND_API_KEY` on the `plant_id_community` service
  (production) with the Railway CLI from their own terminal; the CLI answered
  "Set variables RESEND_API_KEY". It is now declared `preserve()` in
  `.railway/railway.ts`. Left open: the todo 733 prod re-read after this
  deploys and a tracked email goes out.

### 2026-12-18 - Review and CodeQL

- `/code-review low` on PR #1502 (P3 policy): one finding, declined. It
  supposed a retry reuses the failed row's uuid, so a second create would
  collide. It cannot: `send_email` makes a fresh `uuid.uuid4()` on every call
  and takes none from its caller, so each outbox attempt gets its own row,
  Idempotency-Key and tag; a failed attempt's row stays `failed`.
- CodeQL alerts 178-180 (clear-text logging, high) on the three new log lines
  were dismissed as false positives with the owner's approval: the taint
  source is the `EmailType.PASSWORD_RESET` label, as for #150-#156.

### 2026-12-18 - Live and verified; completed

- PR #1502 merged (b1b853ad) and deployed 01:56 UTC 2026-12-19. The first key
  set was not the Resend API key: 4 attempts failed with
  `resend_api status=401 name=validation_error`, classed transient, so the
  outbox kept retrying. The owner set the right key (live from 02:40 UTC) and
  the reply was delivered.
- Todo 733's read (owner-approved, counts only) since the deploy: 2 rows sent
  through the API, both with Resend's email id, both `delivered`, their
  `email.delivered` events linked; `delivered_at − sent_at` 0.82 s and
  0.92 s. Recorded in `docs/operations/notification-baseline.md`.
