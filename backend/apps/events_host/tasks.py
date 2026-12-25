"""Sending event notices from the delivery outbox: phone push, browser push
and email.

Each batch task follows the forum's order (``apps.forum_host.tasks``): read and
recheck, claim, hold for quiet hours, send, and record each member's outcome
right after their send. Unlike the forum's, these tasks take only ids: the text
is in the claimed rows, and a batch with no rows sends nothing.
"""

import logging
from collections import defaultdict
from collections.abc import Callable, Iterable, Iterator, Mapping
from contextlib import contextmanager
from dataclasses import asdict
from datetime import datetime
from enum import Enum, auto
from typing import Any, NamedTuple
from uuid import UUID

from apps.core import delivery
from apps.core import fcm as core_fcm
from apps.core.models import DeliveryIntent
from apps.core.push_devices import device_tokens_for_users
from apps.core.services.email_service import EmailOutcome, EmailService, EmailType
from apps.forum_host import constants, pacing
from apps.forum_host.eligibility import (
    REASON_INACTIVE,
    REASON_MISSING,
    REASON_NO_DESTINATION,
    REASON_PREFERENCE,
)
from apps.forum_host.tasks import recipient_chunks
from apps.users.models import PushSubscription, User
from apps.users.services import (
    NotificationService,
    web_push_enabled,
    web_push_session,
)
from celery import shared_task
from celery.exceptions import SoftTimeLimitExceeded
from django.db import OperationalError
from django.utils import timezone
from wagtail_events.calendar_file import at_date
from wagtail_events.conf import get_setting
from wagtail_events.models import Event, EventDate
from wagtail_events.signals import ChangeKind

from .constants import DEVICE_MAX_RETRIES, DEVICE_RETRY_DELAY, URGENT_WINDOW
from .notices import Notice

logger = logging.getLogger(__name__)

# Newer notices about the same event cover all this one tells.
REASON_SUPERSEDED = "superseded"
# "Back on", to someone who was never told that the date was off.
REASON_CANCEL_NOT_SENT = "cancel_not_sent"

# Sized to one chunk of recipients, as the forum's batch tasks are.
BATCH_OPTIONS: dict[str, Any] = {
    "autoretry_for": (OperationalError,),
    "retry_backoff": constants.NOTIFICATION_BATCH_RETRY_DELAY,  # a factor
    "max_retries": constants.NOTIFICATION_BATCH_MAX_RETRIES,
    "soft_time_limit": constants.NOTIFICATION_BATCH_SOFT_TIME_LIMIT,
    "time_limit": constants.NOTIFICATION_BATCH_TIME_LIMIT,
    "ignore_result": True,
}


def notice_key(change_id: str) -> str:
    """The collapse key and browser tag. One per edit: a repeat of a notice
    replaces itself, and two notices never replace each other."""
    return f"event-notice-{change_id}"


# --- the rows of one run ----------------------------------------------------------


class _Claim:
    """The outbox rows one run owns, by member, until each has its outcome.

    Leaving the ``with`` block on the soft time limit or a database error hands
    the rest back, for reconciliation or the task's own retry. Any other error
    leaves them claimed until the lease ends, so a bug spends their attempts.
    """

    def __init__(self, kind: str, batch_id: str, user_ids: Iterable[int]):
        self.rows = delivery.claim_batch(kind, batch_id, user_ids)

    def __enter__(self) -> "_Claim":
        return self

    def __exit__(self, exc_type: type[BaseException] | None, *args: Any) -> None:
        if exc_type and issubclass(exc_type, (SoftTimeLimitExceeded, OperationalError)):
            self.finish(delivery.release, list(self.rows))

    def finish(
        self, mark: Callable[..., Any], user_ids: Iterable[int], *args: Any
    ) -> None:
        """Record an outcome. A failed write is only logged: raising would make
        the task retry a send already made. That row is redriven after its
        lease."""
        rows = [self.rows.pop(pk) for pk in user_ids if pk in self.rows]
        if not rows:
            return
        try:
            mark(rows, *args)
        except OperationalError as exc:
            logger.error(
                "[DELIVERY] could not record an event notice outcome: %s",
                type(exc).__name__,
            )

    def hold(self, releases: Mapping[int, datetime]) -> None:
        """Hold these members' rows. A failed write is raised: the notice was
        not sent, and sending it now would break their quiet hours."""
        by_release: dict[datetime, list[int]] = defaultdict(list)
        for pk, release in releases.items():
            if pk in self.rows:
                by_release[release].append(pk)
        for release, pks in by_release.items():
            delivery.mark_held([self.rows[pk] for pk in pks], release)
            for pk in pks:
                del self.rows[pk]


class _Row(NamedTuple):
    pk: int
    notice: Notice


def _read_rows(kind: str, batch_id: str, user_ids: list[int]) -> dict[int, _Row]:
    """Each member's own notice, for those who have one. Rows that cannot be
    read are finished as failed."""
    rows: dict[int, _Row] = {}
    unreadable = []
    for user_id, pk, payload in DeliveryIntent.objects.filter(
        kind=kind, batch_id=batch_id, recipient_id__in=user_ids
    ).values_list("recipient_id", "pk", "payload"):
        try:
            rows[user_id] = _Row(pk, Notice.from_payload(payload))
        except ValueError:
            unreadable.append(user_id)
    if unreadable:
        logger.error(
            "[DELIVERY] %d unreadable %s payload(s), not sent", len(unreadable), kind
        )
        with _Claim(kind, batch_id, unreadable) as claim:
            claim.finish(delivery.mark_failed, unreadable, "bad_payload")
    return rows


def _date_uuids(rows: Mapping[int, _Row]) -> dict[int, UUID]:
    """The date to open for each member whose notice counts exactly one, unless
    it no longer exists. ``rows`` are all of one event."""
    single = {
        user_id: row.notice.date_ids[0]
        for user_id, row in rows.items()
        if len(row.notice.date_ids) == 1
    }
    slug = next(iter(rows.values())).notice.slug
    uuids = dict(
        EventDate.objects.filter(
            pk__in=set(single.values()), event__slug=slug
        ).values_list("pk", "uuid")
    )
    return {
        user_id: uuids[date_id]
        for user_id, date_id in single.items()
        if date_id in uuids
    }


def _link(event_url: str, date_uuid: UUID | None) -> str:
    """``event_url``, at the date if there is one. "" stays ""."""
    return at_date(event_url, date_uuid) if event_url and date_uuid else event_url


def _pushes_since(slug: str, user_ids: list[int], pk: int) -> dict[int, list[_Row]]:
    """Each member's notices of one event after the row ``pk``, oldest first.

    The phone push rows are the record of notices for every channel: they are
    written for everyone told and for every edit, whatever the switches, and
    before the edit's other rows. So a push row with a higher pk is a later
    edit's."""
    pushes: dict[int, list[_Row]] = defaultdict(list)
    newer = DeliveryIntent.objects.filter(
        kind=delivery.Kind.EVENT_PUSH,
        recipient_id__in=user_ids,
        pk__gt=pk,
        payload__slug=slug,
    ).order_by("pk")
    for user_id, push_pk, payload in newer.values_list("recipient_id", "pk", "payload"):
        if user_id is None:
            continue
        try:
            pushes[user_id].append(_Row(push_pk, Notice.from_payload(payload)))
        except ValueError:
            continue
    return pushes


def _is_overtaken(row: _Row, pushes: Iterable[_Row]) -> bool:
    later = [push.notice for push in pushes if push.pk > row.pk]
    return row.notice.overtaken_by(later)


def _overtaken(rows: Mapping[int, _Row]) -> set[int]:
    """The members whose notice is replaced by newer ones about the same event.
    ``rows`` are all of one event."""
    slug = next(iter(rows.values())).notice.slug
    pushes = _pushes_since(slug, list(rows), min(row.pk for row in rows.values()))
    return {
        user_id
        for user_id, row in rows.items()
        if _is_overtaken(row, pushes.get(user_id, ()))
    }


class _Earlier(NamedTuple):
    notice: Notice
    said: bool


def _cancellation_unheard(kind: str, rows: Mapping[int, _Row]) -> set[int]:
    """The members whose notice says only that dates are back on, and who were
    never told on this channel that they were off. ``rows`` are all of one
    event."""
    back_on = {
        user_id: row
        for user_id, row in rows.items()
        if row.notice.kind == ChangeKind.RESTORED and not row.notice.news
    }
    if not back_on:
        return set()
    earlier = _earlier_notices(kind, back_on)
    return {
        user_id
        for user_id, row in back_on.items()
        if not any(
            _needs_back_on(date_id, earlier.get(user_id, ()))
            for date_id in row.notice.date_ids
        )
    }


def _is_said(row: _Row, status: str, reason: str, pushes: Iterable[_Row]) -> bool:
    """Whether the member must be taken to know what an earlier row says. A
    cancellation counts unless it surely was not and will not be sent. Any other
    counts only once sent, as it may never arrive and a later edit can still
    overtake it."""
    if not row.notice.urgent:
        sent = status == DeliveryIntent.Status.SENT
        return sent and reason != delivery.HANDED_OFF
    if status == DeliveryIntent.Status.PENDING:
        return not _is_overtaken(row, pushes)
    return status != DeliveryIntent.Status.SUPPRESSED or reason not in (
        REASON_SUPERSEDED,
        REASON_CANCEL_NOT_SENT,
    )


def _earlier_notices(kind: str, rows: Mapping[int, _Row]) -> dict[int, list[_Earlier]]:
    """Each member's notices on this channel before their row, newest first."""
    slug = next(iter(rows.values())).notice.slug
    found: list[tuple[int, _Row, str, str]] = []
    older = DeliveryIntent.objects.filter(
        kind=kind,
        recipient_id__in=list(rows),
        pk__lt=max(row.pk for row in rows.values()),
        payload__slug=slug,
    ).order_by("-pk")
    for user_id, pk, payload, status, reason in older.values_list(
        "recipient_id", "pk", "payload", "status", "last_error"
    ):
        if user_id is None or pk >= rows[user_id].pk:
            continue
        try:
            row = _Row(pk, Notice.from_payload(payload))
        except ValueError:
            continue
        found.append((user_id, row, status, reason))
    pending = [
        row.pk for _, row, status, _ in found if status == DeliveryIntent.Status.PENDING
    ]
    pushes = _pushes_since(slug, list(rows), min(pending)) if pending else {}

    earlier: dict[int, list[_Earlier]] = defaultdict(list)
    for user_id, row, status, reason in found:
        said = _is_said(row, status, reason, pushes.get(user_id, ()))
        earlier[user_id].append(_Earlier(row.notice, said))
    return earlier


def _needs_back_on(date_id: int, earlier: Iterable[_Earlier]) -> bool:
    """Whether a member with these ``earlier`` notices, newest first, must be
    told that the date is back on. When in doubt, they are, with one known limit:
    a cancellation that has passed its checks but is not yet claimed looks unsent
    here, so it can go out while the "back on" does not."""
    cancellation_unsaid = False
    for notice, said in earlier:
        if date_id not in notice.date_ids:
            continue
        if said:
            if notice.kind == ChangeKind.CHANGED:
                # They know it is on, unless a cancellation since has no row.
                return not cancellation_unsaid
            return notice.urgent
        if notice.urgent:
            cancellation_unsaid = True
        elif notice.news:
            return True  # a new time or place they have not heard of
    return not cancellation_unsaid


def _why_not(user: User | None, switch: str, destination: Any) -> str | None:
    """Why ``user`` gets nothing on this channel now, or None."""
    if user is None:
        return REASON_MISSING
    if not user.is_active:
        return REASON_INACTIVE
    if not getattr(user, switch):
        return REASON_PREFERENCE
    return None if destination else REASON_NO_DESTINATION


def _goes_now(notice: Notice, release: datetime, now: datetime) -> bool:
    """Whether a notice is sent inside quiet hours that end at ``release``."""
    starts_at = datetime.fromisoformat(notice.starts_at)
    if notice.urgent and starts_at <= now + URGENT_WINDOW:
        return True
    # Later would be too late to be of use. Of a date under way, only its
    # cancellation is worth waking anyone for.
    return now < starts_at <= release


@contextmanager
def _claimed(
    kind: str,
    batch_id: str,
    rows: Mapping[int, _Row],
    users: Mapping[int, User],
    switch: str,
    destinations: Mapping[int, Any],
) -> Iterator[tuple[_Claim, list[User]]]:
    """Recheck, claim and hold. Yields the claim and whom to send to now.

    Every read is made before the claim, so a database error in one retries the
    task with nothing claimed."""
    user_ids = list(rows)
    overtaken = _overtaken(rows)
    unheard = _cancellation_unheard(kind, rows)
    refused: dict[str, list[int]] = defaultdict(list)
    for pk in user_ids:
        reason = _why_not(users.get(pk), switch, destinations.get(pk))
        if reason is None and pk in overtaken:
            reason = REASON_SUPERSEDED
        if reason is None and pk in unheard:
            reason = REASON_CANCEL_NOT_SENT
        if reason is not None:
            refused[reason].append(pk)
    now = timezone.now()
    held = {
        pk: release
        for pk, release in pacing.quiet_releases(user_ids, now).items()
        if not _goes_now(rows[pk].notice, release, now)
    }
    with _Claim(kind, batch_id, user_ids) as claim:
        for reason, pks in refused.items():
            claim.finish(delivery.mark_suppressed, pks, reason)
        claim.hold(held)
        yield claim, [users[pk] for pk in user_ids if pk in claim.rows]


def _channel_off(kind: str, batch_id: str, user_ids: list[int]) -> None:
    """Finish a batch whose channel is not configured. Not an error: the server
    may run without it on purpose."""
    logger.info("[DELIVERY] %s is not configured, batch dropped", kind)
    with _Claim(kind, batch_id, user_ids) as claim:
        claim.finish(delivery.mark_suppressed, user_ids, "channel_off")


# --- phones -----------------------------------------------------------------------


class _Result(Enum):
    SENT = auto()
    TRANSIENT = auto()
    CREDENTIALS = auto()  # the server's setup or another project's token
    PERMANENT = auto()


def _send_to_device(
    fcm: Any, user_id: int, token: str, notice: Notice, date_uuid: UUID | None
) -> _Result:
    """One FCM send. A dead token is forgotten. Logs the error's type only."""
    data = {"type": "event_notice", "event_slug": notice.slug, "kind": notice.kind}
    if date_uuid:
        data["event_date"] = str(date_uuid)
    try:
        core_fcm.send_fcm_message(
            fcm, token, data, (notice.title, notice.body), notice_key(notice.change_id)
        )
    except SoftTimeLimitExceeded:
        raise
    except Exception as exc:
        if core_fcm.is_fcm_credentials_error(exc):
            result = _Result.CREDENTIALS
        elif core_fcm.is_permanent_fcm_error(exc):
            result = _Result.PERMANENT
            if core_fcm.is_dead_fcm_token_error(exc):
                core_fcm.clear_dead_fcm_token(user_id, token)
        else:
            result = _Result.TRANSIENT
        logger.warning(
            "[FCM] event notice to one device of user=%s failed: %s (%s)",
            user_id,
            type(exc).__name__,
            result.name.lower(),
        )
        return result
    logger.info("[FCM] event notice sent to one device of user=%s", user_id)
    return _Result.SENT


@shared_task(**BATCH_OPTIONS)
def send_event_push_batch(recipient_ids: list[int], batch_id: str) -> None:
    """Phone push, to every device of each member."""
    from apps.core.firebase_config import get_fcm_client, is_firebase_available

    kind = delivery.Kind.EVENT_PUSH
    if not is_firebase_available():
        _channel_off(kind, batch_id, recipient_ids)
        return
    rows = _read_rows(kind, batch_id, recipient_ids)
    if not rows:
        return
    fcm = get_fcm_client()
    users = User.objects.in_bulk(recipient_ids)
    tokens = device_tokens_for_users(recipient_ids)
    date_uuids = _date_uuids(rows)
    with _claimed(
        kind,
        batch_id,
        rows,
        users,
        "event_push_notifications",
        tokens,
    ) as (claim, sending):
        if not sending:
            return
        if fcm is None:
            logger.error("[FCM] FCM client unavailable, event notices not sent")
            claim.finish(delivery.mark_retry, list(claim.rows), "fcm_unavailable")
            return
        anyone_reached = False
        credentials_failures = 0
        for user in sending:
            result = _push_to_member(
                fcm,
                user.pk,
                tokens[user.pk],
                rows[user.pk],
                date_uuids.get(user.pk),
                claim,
            )
            anyone_reached = anyone_reached or result is _Result.SENT
            if result is not _Result.CREDENTIALS:
                continue
            credentials_failures += 1
            if (
                not anyone_reached
                and credentials_failures >= core_fcm.FCM_CREDENTIALS_STOP_FAILURES
            ):
                # Taken as the server's setup: the rest would fail the same way
                # now, so they wait in the outbox.
                claim.finish(delivery.mark_retry, list(claim.rows), "fcm_credentials")
                break
    if credentials_failures:
        logger.error(
            "[FCM] event notices failed on a Firebase credentials error for %d "
            "recipient(s); tokens kept",
            credentials_failures,
        )


def _push_to_member(
    fcm: Any,
    user_id: int,
    tokens: list[str],
    row: _Row,
    date_uuid: UUID | None,
    claim: _Claim,
) -> _Result:
    """Push to one member's devices and record the outcome. A device that failed
    for now while another got the push, or never can, retries alone: nobody who
    has the notice gets it twice."""
    results: dict[str, _Result] = {}
    out_of_time: SoftTimeLimitExceeded | None = None
    for token in tokens:
        try:
            results[token] = _send_to_device(fcm, user_id, token, row.notice, date_uuid)
        except SoftTimeLimitExceeded as exc:
            if _Result.SENT not in results.values():
                raise  # nobody has it: the row goes back
            out_of_time = exc
            break
    # With the devices the time limit left out.
    again = [
        token
        for token in tokens
        if results.get(token, _Result.TRANSIENT) is _Result.TRANSIENT
    ]
    if _Result.SENT in results.values():
        claim.finish(delivery.mark_sent, [user_id])
        _hand_off(user_id, again, row)
        if out_of_time:
            raise out_of_time
        return _Result.SENT
    if again:
        if len(again) < len(tokens) and _hand_off(user_id, again, row):
            claim.finish(delivery.mark_sent, [user_id], delivery.HANDED_OFF)
        else:
            claim.finish(delivery.mark_retry, [user_id], "fcm_transient")
    elif _Result.CREDENTIALS in results.values():
        claim.finish(delivery.mark_failed, [user_id], "fcm_credentials")
    else:
        claim.finish(delivery.mark_failed, [user_id], "permanent")
    if _Result.CREDENTIALS in results.values():
        return _Result.CREDENTIALS
    return _Result.TRANSIENT if again else _Result.PERMANENT


def _hand_off(user_id: int, tokens: list[str], row: _Row) -> bool:
    """Give each device its own retry. False when the broker took none."""
    accepted = False
    for token in tokens:
        try:
            send_event_push_to_device.delay(user_id, asdict(row.notice), token, row.pk)
            accepted = True
        except SoftTimeLimitExceeded:
            raise
        except Exception as exc:
            # The type only: a broker error can carry its URL.
            logger.error(
                "[FCM] event notice device retry not enqueued (user=%s): %s",
                user_id,
                type(exc).__name__,
            )
    return accepted


@shared_task(
    bind=True,
    max_retries=DEVICE_MAX_RETRIES,
    default_retry_delay=DEVICE_RETRY_DELAY,
    ignore_result=True,
)
def send_event_push_to_device(
    self: Any, user_id: int, payload: dict[str, Any], token: str, row_id: int
) -> None:
    """One device's retry, after its member's outbox row was finished. Rechecks,
    and is never held: another device may already have shown the notice."""
    from apps.core.firebase_config import get_fcm_client

    try:
        notice = Notice.from_payload(payload)
    except ValueError:
        logger.error("[FCM] unreadable event notice device retry (user=%s)", user_id)
        return
    try:
        user = User.objects.filter(pk=user_id).first()
        mine = token in device_tokens_for_users([user_id]).get(user_id, [])
        if _why_not(user, "event_push_notifications", mine) is not None:
            return
        rows = {user_id: _Row(row_id, notice)}
        if _overtaken(rows):
            return
        date_uuid = _date_uuids(rows).get(user_id)
        fcm = get_fcm_client()
        result = (
            _Result.TRANSIENT
            if fcm is None
            else _send_to_device(fcm, user_id, token, notice, date_uuid)
        )
    except OperationalError:
        result = _Result.TRANSIENT
    if result is not _Result.TRANSIENT:
        return
    # Checked here because Celery's own give-up error prints the arguments,
    # which hold the token.
    if self.request.retries >= self.max_retries:
        logger.warning("[FCM] event notice device retry gave up (user=%s)", user_id)
        return
    raise self.retry(countdown=self.default_retry_delay * 2**self.request.retries)


# --- browsers ---------------------------------------------------------------------


@shared_task(**BATCH_OPTIONS)
def send_event_web_push_batch(recipient_ids: list[int], batch_id: str) -> None:
    """Browser push, to every subscribed browser of each member."""
    kind = delivery.Kind.EVENT_WEB_PUSH
    if not web_push_enabled():
        _channel_off(kind, batch_id, recipient_ids)
        return
    rows = _read_rows(kind, batch_id, recipient_ids)
    if not rows:
        return
    users = User.objects.in_bulk(recipient_ids)
    browsers: dict[int, list[PushSubscription]] = defaultdict(list)
    for subscription in PushSubscription.objects.filter(
        user_id__in=recipient_ids, is_active=True
    ).select_related("user"):
        browsers[subscription.user_id].append(subscription)
    date_uuids = _date_uuids(rows)
    with (
        _claimed(
            kind,
            batch_id,
            rows,
            users,
            "event_push_notifications",
            browsers,
        ) as (claim, sending),
        web_push_session() as session,
    ):
        for user in sending:
            _push_to_browsers(
                user.pk,
                browsers[user.pk],
                rows[user.pk].notice,
                date_uuids.get(user.pk),
                claim,
                session,
            )


def _push_to_browsers(
    user_id: int,
    subscriptions: list[PushSubscription],
    notice: Notice,
    date_uuid: UUID | None,
    claim: _Claim,
    session: Any,
) -> None:
    """Push to one member's browsers and record the outcome."""
    url = _link(f"/events/{notice.slug}", date_uuid)
    reached: list[int] = []
    try:
        for subscription in subscriptions:
            if NotificationService.send_web_push_notification(
                subscription,
                title=notice.title,
                body=notice.body,
                icon="/favicon.svg",
                badge="/favicon.svg",
                data={"url": url, "event": "event_notice"},
                tag=notice_key(notice.change_id),
                requests_session=session,
                mark_used=False,
            ):
                reached.append(subscription.pk)
    except (SoftTimeLimitExceeded, OperationalError):
        if reached:
            claim.finish(delivery.mark_sent, [user_id])
        raise
    if reached:
        claim.finish(delivery.mark_sent, [user_id])
        try:
            PushSubscription.objects.filter(pk__in=reached).update(
                last_used=timezone.now()
            )
        except OperationalError as exc:
            logger.warning(
                "[WEB_PUSH] could not record last_used: %s", type(exc).__name__
            )
    elif any(subscription.is_active for subscription in subscriptions):
        # Still active, so not a 404 or 410: worth another attempt.
        claim.finish(delivery.mark_retry, [user_id], "web_push_failed")
    else:
        claim.finish(delivery.mark_failed, [user_id], "subscription_gone")


# --- email ------------------------------------------------------------------------


def _event_url(slug: str) -> str:
    """The event's page, or "" when there is none: the event was deleted or
    removed. A cancelled event keeps its page."""
    template: str = get_setting("EVENT_URL_TEMPLATE")
    live = Event.objects.filter(slug=slug).exclude(status=Event.REMOVED)
    return template.format(slug=slug) if template and live.exists() else ""


@shared_task(**BATCH_OPTIONS)
def send_event_email_batch(recipient_ids: list[int], batch_id: str) -> None:
    """Email. ``EmailService`` applies the account's email rules: the master
    switch, a verified address and suppressions."""
    kind = delivery.Kind.EVENT_EMAIL
    rows = _read_rows(kind, batch_id, recipient_ids)
    if not rows:
        return
    users = User.objects.in_bulk(recipient_ids)
    # A batch is one edit, so one event.
    event_url = _event_url(next(iter(rows.values())).notice.slug)
    date_uuids = _date_uuids(rows)
    service = EmailService()
    with _claimed(
        kind,
        batch_id,
        rows,
        users,
        "event_email_notifications",
        {pk: user.email for pk, user in users.items()},
    ) as (claim, sending):
        for user in sending:
            notice = rows[user.pk].notice
            service.last_outcome = None
            sent = service.send_email(
                EmailType.EVENT_NOTICE,
                user,
                notice.title,
                "event_notice",
                {
                    "notice_title": notice.title,
                    "notice_body": notice.body,
                    "event_url": _link(event_url, date_uuids.get(user.pk)),
                },
            )
            logger.info("[EMAIL] event notice to user=%s: sent=%s", user.pk, sent)
            if sent:
                claim.finish(delivery.mark_sent, [user.pk])
            elif service.last_outcome == EmailOutcome.SUPPRESSED:
                reason = service.last_suppression_reason or REASON_PREFERENCE
                claim.finish(delivery.mark_suppressed, [user.pk], reason)
            elif service.last_outcome == EmailOutcome.PERMANENT:
                claim.finish(delivery.mark_failed, [user.pk], "permanent")
            else:
                claim.finish(delivery.mark_retry, [user.pk], "smtp_transient")


# --- reconciliation ---------------------------------------------------------------

BATCH_TASKS: dict[str, Any] = {
    delivery.Kind.EVENT_PUSH: send_event_push_batch,
    delivery.Kind.EVENT_WEB_PUSH: send_event_web_push_batch,
    delivery.Kind.EVENT_EMAIL: send_event_email_batch,
}


def redrive_event_deliveries(rows: Iterable[DeliveryIntent]) -> None:
    """Queue due rows again, each batch to the task that owns its channel. A
    broker error is raised to ``reconcile``, which logs it."""
    groups: dict[tuple[str, str], list[int]] = defaultdict(list)
    for row in rows:
        if row.recipient_id is not None:
            groups[(row.kind, str(row.batch_id))].append(row.recipient_id)
    for (kind, batch_id), user_ids in groups.items():
        for chunk in recipient_chunks(user_ids):
            BATCH_TASKS[kind].delay(chunk, batch_id)
