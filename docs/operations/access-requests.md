# Access, correction and deletion requests

Taken on 2026-11-10 (auth + legal audit, row L13; todo 707).

What to do when a person emails `[[CONTACT_EMAIL]]` asking to see, correct,
receive a copy of, or delete their personal information, or to object to a
use of it. The Privacy Policy promises all of these
(`web/src/content/legal/privacy.{en,es,fr}.md`, "Your rights").

There is no export tool. Every step below is done by hand by the operator.
This is a reading of the statute text, not legal advice.

## Deadlines

Answer within **20 business days** of receiving the request, and never later
than **30 calendar days**. If the answer is yes, carry it out within 15
business days after answering.

- Mexico, LFPDPPP art. 31: 20 business days to answer, 15 more to carry it
  out; each can be extended once, for the same length, with a reason.
- The Privacy Policy: 30 days, or sooner where the law where the person
  lives sets a shorter time.

The request is free (LFPDPPP art. 34; the policy says so). Log the date
received on the day it arrives: the clock starts then, not when it is read.

## 1. Confirm who is asking

Do not disclose or change anything until this is done.

- The request must come from the account's email address. Reply to that
  address, not to a different one given in the message, and ask the person to
  confirm.
- If they no longer have that address, ask for the username and two things
  only the owner would know (for example the month the account was made and
  the name of a garden bed). Collect no identity documents.
- A request made for someone else needs that person's confirmation from the
  account's address. For a child under the minimum age, the parent's request
  is enough to delete; see section 4.
- If identity cannot be confirmed, say so in the reply, within the deadline.

## 2. Access, or a portable copy

Collect from every store in `docs/legal/data-inventory.md`:

| Store | What to collect | How |
|-------|-----------------|-----|
| Postgres | Account and profile, consent record, garden data, scans and results, health checks, community events, events they host, replies to events, forum posts, topics, sent messages, reports filed (forum and events), blocks and mutes, newsletter subscription, push-token presence | Django admin or `manage.py shell` against production, filtered by the user's id |
| Postgres, email log | Emails sent, delivery and bounce records, click records (90 days) | `EmailNotification` rows for the user and the address |
| Postgres, event notices | Title, dates and place of events they were attending, as told to them (14 days) | `DeliveryIntent` rows for the user, kinds `event_push`, `event_web_push` and `event_email` |
| Postgres, blog views | IP address, browser and referrer per view (90 days) | `BlogPostView` rows for the user |
| Postgres, audit log | Entries about the user or made by the user (90 days) | django-auditlog `LogEntry` rows |
| Firestore | Saved plants | `users/{firebase_uid}/identified_plants` |
| File storage | Avatar, scan photos, images in their posts, cover photos of their events | The file names on the rows above |

Leave out other people's information: the other side of a private
conversation, who reported them, and moderator notes about other members.

Send the copy as JSON files plus the image files, in one archive, to the
account's address. That is the portable format. Also name the processors and
countries in `docs/operations/processors.md`, which the policy lists.

## 3. Correction

The person can edit their profile, garden data and posts themselves. For
anything they cannot edit (username, a record with a wrong date), change it
in the admin and reply saying what was changed.

**An address or photo on an event, cancelled or not.** The host can change or
remove the address, the other details and the photo, after cancelling too. Staff
can do it for them:

- **Address and other details.** Wagtail admin, Events > Events: open the event,
  edit and save. The address can be left empty. An in-person event must keep a
  venue name, city, region and country, so replace those rather than clear them.
- **A note on a date.** Not in the admin. Staff with the "change event"
  permission can change it through the API until the date is over:
  `PATCH /api/v1/events/<slug>/dates/<uuid>/`.
- **Photo, to remove it.** The event's edit page only shows it. Delete the image
  in the Wagtail admin's Images library, collection "Event covers": that takes it
  off the event and deletes the file. The library does not list the events that
  use an image, so check that it is the right one and that nothing else uses it.
- **Photo, to replace it.** Not in the admin: the host uploads the new one, or
  staff with the same permission send it to `PUT /api/v1/events/<slug>/cover/`.
  Do not swap the file in the Images library, which does not strip the new
  photo's location and camera data.

Use "Remove event" in the admin only when the whole page must go. The page is
then hidden from everyone and its cover photo is taken off; the rest stays in the
database, visible to staff only. A removed event cannot be brought back. Say all
of this in the reply.

**The photo's old addresses.** Photos are served from `media.houseplant-md.com` with
permission to be cached for a year. When the app deletes a file it also asks
Cloudflare to clear the cached copies, about ten minutes later, for the photo and
every smaller copy (`apps/core/media_cache.py`). That needs `CLOUDFLARE_ZONE_ID` and
`CLOUDFLARE_CACHE_PURGE_TOKEN` on Railway; until both are set, the addresses wait.

1. **Before** the photo goes, copy two of its addresses, to check with later: the
   one the event page shows (`cover_url` in `GET /api/v1/events/<slug>/`) and the
   full-size one (the file link on the image's page in the Images library).
2. Remove or replace the photo, or remove the event.
3. After fifteen minutes, open both addresses in a private window. Neither may show
   the photo. If one does, the file may still be stored: a photo that something
   else uses is only taken off the event, not deleted.
4. If the file is gone but an address still opens, or the photo was deleted before
   the automatic clearing was live (2026-12-24), clear it by hand. In the Cloudflare
   dashboard, for the site's domain: Caching > Configuration > Purge Cache > Custom
   Purge, purge by **Hostname**, and enter `media.houseplant-md.com`. Other photos
   are not lost: Cloudflare fetches them again when they are next opened.

A browser that already loaded the photo may keep its own copy for up to a year,
and we cannot clear that. Say so in the reply.

## 4. Deletion

- **Whole account.** Point them to the app's settings, the website's settings
  or `/delete-account`. If they cannot sign in, delete it for them from the
  admin's delete action. Never delete the user row directly: the action calls
  `request_account_deletion`, which also erases Firebase and the files.
- **Under the minimum age.** Use the admin's under-age delete action (the one
  that blocks re-sign-up; reason `under_13`). It reaches further: reported posts
  and events, messages they sent, their quoted words and the text of reports they
  filed.
  Then send the processor requests in `docs/operations/processors.md`.
- **One post.** Remove it in the forum's moderation tools and reply.
- **What is kept, and why,** is listed in the policy under "When you delete
  your account". Say so in the reply if any of it applies.

## 5. Objection or withdrawal of consent

- **Email.** Unsubscribe them and confirm.
- **Email click records and blog-view logging.** The person can turn both
  off themselves: "Usage records" in the website's settings or the app's
  profile. Staff can set the same field (`usage_records`) on the user in the
  admin. Off, no new `EmailClick` or `BlogPostView` row is written for the
  account. To clear the past as well, delete their existing rows; otherwise
  they age out in 90 days.
- **A private message the spam screen refused.** The message was not kept.
  Look at the screen's log entry for the time they give, and reply with what
  happened and whether their account's standing was changed.

## 6. Reply and record

The reply says what was done, or why not, and that they can complain to the
regulator for where they live (the policy lists them).

Keep one line per request: date received, kind, how identity was confirmed,
date answered, what was done, and any processor requests sent. Do not keep
the copy that was sent. Where this record lives is decided at launch, with
the breach register (todo 702); until then, a private note.
