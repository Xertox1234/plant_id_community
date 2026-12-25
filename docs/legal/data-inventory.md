# Data inventory

<!-- version: 2026-11-25 -->

This is the source of truth the Privacy Policy is written from
(`web/src/content/legal/privacy.{en,fr,es}.md`). When the code changes what it
collects, where it sends it or how long it keeps it, update this file first,
then the three policy texts. Taken on 2026-11-06; brought level with policy
version 2026-11-25 on 2026-11-25.

## What is collected

- **Account.** Email, username, first and last name, bio, free-text location,
  website, avatar (public storage, EXIF removed), Firebase UID, Google
  sign-in, and the policy version accepted (with the time of
  acceptance, recorded by the server at sign-up).
- **Scans.** Photos are stored privately and re-encoded without EXIF.
  Undecided scans are deleted after 24 h; kept ones stay until removed or the
  account is deleted. The photos go to Plant.id (FlowerChecker s.r.o., Czech
  Republic) and PlantNet (France).
- **Garden data** (beds, plants, care tasks, harvests), and Firestore saved
  plants (`users/{uid}/identified_plants`).
- **Disease-diagnosis location note.** An optional free-text `location` (max
  200 characters, e.g. "east-facing window") on a plant health check
  (`PlantDiseaseRequest.location`). Typed by the user, not device location.
  Stored with the request and visible only to its owner (the viewset filters
  by user). Not in the audit log.
- **Community events** (`CommunityEvent`, `/api/v1/calendar/events/`). The older
  events feature; it stays until slice 5 of the events project removes it. An
  organizer may enter a venue name, street `address`, `latitude`/`longitude`,
  `contact_email` and `contact_phone`, all typed by the user, not device
  location. The organizer picks the visibility (`public`, `local`, `zone`,
  `friends`, `private`; default `local`). Anyone who can see an event gets the
  detail fields, address and contact details included; the code does no
  masking (the model help text says "masked", but nothing implements it), and
  a `public` event is readable by signed-out visitors.
- **Events** (`wagtail_events`, `/api/v1/events/`; "Events and markets" in the
  policy). The new events feature, separate from the community events above.
  - **What a host enters.** Title, category, dates, times and time zone, and a
    venue or an online link; any part of a place needs its city, region and
    country. Optional: street address, description, web link, repeat rule, a note
    on a date, a cover photo. No contact fields and no coordinates.
  - **Who sees it.** Always public, venue and address included: there is no
    visibility setting, and the page, the list and the calendar file answer
    signed-out visitors. A cancelled or past event keeps its page. The host is
    shown by username, avatar and, when set, forum display name, never by first
    and last name.
  - **Cover photo.** Rebuilt from its pixels, so no EXIF or other metadata is
    stored. Kept in public storage: the file opens for anyone with its address.
    Deleted when the host replaces or removes it, staff remove the event, or the
    account is deleted, unless something else uses the image.
  - **Attendance.** One reply per member and date, `attending` or
    `not_attending`. The attending count is public. Signed-in members see who is
    attending, past dates included, except members they blocked or who blocked
    them; a host still sees members they blocked who attend their event. A
    `not_attending` reply is shown only to the member who gave it. A reply can
    be withdrawn until the date is over or cancelled; after that it stays. It
    counts again, and can be withdrawn again, if the date is put back on. A
    `not_attending` reply also goes when an edit of the repeat rule deletes its
    date (a date somebody attends is cancelled instead, and keeps its replies).
  - **Reports.** Reporter, reason and optional detail (max 1,000 characters),
    read by moderators. Kept, closed ones too, as long as the event.
  - **How long.** A host can cancel an event that is not over, but not delete
    it. They can put a cancelled event or date that is not over back on; for a
    date, its day must also still be in the event's schedule. The details
    (address included) and the cover can be changed or removed after cancelling
    too; the dates of a cancelled event only once it is back on. A note on a
    date can be changed until the date is over, cancelled or not. A cancelled or
    past event stays public. Events and replies stay until the account is
    deleted. An event staff remove answers 404 to everyone on the API, staff
    included, and shows only in the admin; its row stays, without the cover.
  - **Forum thread.** Only if the host asks for one. `EventThread` links the event
    to a forum topic in the host's name: its title and first post are copies of
    the event's title and description, never the address or dates, and follow the
    forum's rules. Later edits to the event do not change them, and the topic
    stays when staff remove the event. Whoever can read the topic also sees the
    event's card there, with their own reply, unless they blocked the host; for a
    removed event it says only that. The link goes with the event or the topic, or
    when the host's account is deleted.
  - **Notices.** Phone push, browser push and, when a date is cancelled, removed
    or back on, email, to members attending. Switches:
    `User.event_push_notifications` and `User.event_email_notifications` (both
    on by default). The finished text (title, dates, venue and city) is stored
    for each member attending, whatever their switches say, and pruned 14 days
    after it is sent, suppressed or failed (`DELIVERY_RETENTION_DAYS`). The
    email log keeps the subject line, which has the event's title, for 90 days
    (`PRIVACY_RETENTION_DAYS`).
- **Forum.** Posts, topics, private messages, reports, blocks and mutes.
  A post shows the member's forum display name or, when none is set, their
  username, never their first and last name.
  A private message a moderator removed keeps its text, for moderators only,
  for 90 days (nightly prune).
- **Automated spam screen.** Posts and private messages from members who are
  new or not yet trusted can be sent to OpenAI while the screen is on
  (`WAGTAILFORUM_SPAM_BACKEND`). A refused private message is not kept.
- **Newsletter.** The subscription.
- **Push tokens.** FCM/APNs on mobile and web push.
- **Email.** Delivery and bounce records (90 days), click records (90 days),
  and a hashed suppression marker kept indefinitely. Purpose: delivering email,
  and knowing which links in our emails are used.
- **Blog page views.** IP, user agent and referrer, for 90 days. Purpose: site
  statistics and abuse prevention.
- **The switch for those two.** `User.usage_records` (on by default; "Usage
  records" in web Settings and the app profile). Off, no new email click row
  and no blog view row is written for that account. A signed-out blog visit
  is still logged.
- **Rate limiting.** IP addresses held briefly in memory.
- **Audit log** (django-auditlog). 90 days. Purpose: security, and a record of
  changes to investigate problems. Records changes to:
  - account and profile: username, email, first/last name, bio, location,
    hardiness zone, trust level, active/staff
    flags, groups/permissions, following (never the password), plus plant
    collections and activity entries (`backend/apps/users/auditlog.py`);
  - plant identification requests and results, disease results, saved plants
    and care instructions (`backend/apps/plant_identification/auditlog.py`);
  - garden data (`backend/apps/garden_calendar/auditlog.py`).
- **Error reports** (Sentry), from the website and the servers; the app sends
  none. Purpose: finding and fixing errors. On the web,
  a session that hits an error is recorded, with text masked; no other
  session is.

## Processors

| Processor | What it receives |
|-----------|------------------|
| Plant.id (FlowerChecker s.r.o., Czech Republic) and PlantNet (France) | Photos |
| Google Firebase | Login, saved plants, push |
| Apple | Push |
| OpenAI | Posts and private messages from new or not-yet-trusted members, while the spam screen is on. While an optional AI feature is on: the title and opening post of public topics (search index) and the text submitted to the feature. No email address |
| Sentry | Crash reports. On the web, a session that hits an error is recorded, with text masked; no other session is |
| Cloudflare | Website and file storage, event covers included |
| Railway | Servers in the US |
| Resend | Email |
| YouTube/Vimeo | Embeds a user posts |
| Apple and Google | In-app purchase status from store receipts (in-app purchase is being built before launch) |

## Not done

No ads, no analytics or tracking SDKs, and no sale of data.

## Storage location

Servers and database: United States (Railway `us-west2`; Firestore `nam5`).
Scan photos also go to Plant.id (Czech Republic) and PlantNet (France). The
other processors are United States companies; the region each account
actually uses is not sourced (todo 701). This is the cross-border transfer
disclosure, and the policy's written information about providers outside
Canada (Alberta PIPA s. 6(2), s. 13.1).

Per-processor detail and deletion routes: `docs/operations/processors.md`.

## Account deletion

From the spec (`docs/superpowers/specs/2026-11-06-legal-policies-and-account-deletion-design.md`,
decisions 9–12).

- **Erased:** account, profile and avatar; garden data; scans and their
  photos; events they host, with dates, covers, replies and reports; their
  replies to other events; Firestore saved plants and the Firebase login; push
  tokens; the
  newsletter subscription; block and mute lists; the address in the email log.
  Forum posts: the body, images and edit history go, and a "[deleted]"
  placeholder keeps each post's place. Audit-log entries are removed within
  90 days by the regular clean-up. Live events are cancelled first, so members
  attending a date still to come are told.
- **Where deletion is offered:** the app's settings, the website's settings,
  and the public `/delete-account` page.
- **Kept:**
  - a record that the account existed and was deleted, with a hashed email.
    Purpose: addresses deleted by staff for abuse, or because the user was
    under 14, are blocked from signing up again by this hash. For a
    self-deleted account the hash is only the record that the account was
    deleted; it does not block sign-up, and it is removed after 90 days
    (`PRIVACY_RETENTION_DAYS`);
  - the hashed "don't email this address" marker;
  - moderation records;
  - posts under an open abuse report, until the report is closed;
  - a hosted event under an open report: status `removed` (404 to everyone on
    the API, staff included; staff see it only in the admin) and its replies
    deleted at once; the rest and the cover are kept until the report is closed
    or 30 days have passed (`FORUM_HELD_POST_DAYS`), then erased by the next
    nightly prune. The cover file still opens at its public address until then;
  - a cover photo that something else on the site uses, a draft included, without
    the link to who uploaded it;
  - notices already written about their events, for the times above;
  - reports they filed on other members' events, with the reporter blanked, until
    the event is deleted;
  - quoted text and mentions in other people's posts;
  - the other person's copy of private messages, shown as from "[deleted]".
- **Under the minimum age (14).** A staff deletion for this reason goes further:
  posts and events under a report are erased at once, the messages the person
  sent are deleted from the other side's copy, their words are removed from
  quotes made with the quote button, and the text of all reports they filed, on
  posts, private messages and events, is erased (#1296). The titles of their
  events still stay in the notices already written for members attending (14 days)
  and in the email subject lines (90 days), as for any account.
