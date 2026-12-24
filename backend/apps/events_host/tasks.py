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
from datetime import datetime, timedelta
from enum import Enum, auto
from typing import Any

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
from wagtail_events.conf import get_setting
from wagtail_events.models import Event

from .notices import Notice

logger = logging.getLogger(__name__)

# An urgent notice about a date this close is sent through quiet hours.
URGENT_WINDOW = timedelta(hours=24)

# Sized to one chunk of recipients, as the forum's batch tasks are.
BATCH_OPTIONS: dict[str, Any] = {
    "autoretry_for": (OperationalError,),
    "retry_backoff": constants.NOTIFICATION_BATCH_RETRY_DELAY,  # a factor
    "max_retries": constants.NOTIFICATION_BATCH_MAX_RETRIES,
    "soft_time_limit": constants.NOTIFICATION_BATCH_SOFT_TIME_LIMIT,
    "time_limit": constants.NOTIFICATION_BATCH_TIME_LIMIT,
    "ignore_result": True,
}


def notice_key(slug: str) -> str:
    """The collapse key and browser tag. One per event, so that a change at one
    event never replaces an undelivered cancellation of another. APNs allows 64
    bytes: the end of a slug is kept, since its last characters are random."""
    prefix = "event-notice-"
    return prefix + slug[-(64 - len(prefix)) :]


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


def _read_notice(kind: str, batch_id: str, user_ids: list[int]) -> Notice | None:
    """The batch's notice; its rows all hold the same one. None when there is
    nothing to send. Rows that cannot be read are finished as failed."""
    payload = (
        DeliveryIntent.objects.filter(kind=kind, batch_id=batch_id)
        .values_list("payload", flat=True)
        .first()
    )
    if payload is None:
        return None
    try:
        return Notice.from_payload(payload)
    except ValueError:
        logger.error("[DELIVERY] unreadable %s payload, not sent", kind)
        with _Claim(kind, batch_id, user_ids) as claim:
            claim.finish(delivery.mark_failed, user_ids, "bad_payload")
        return None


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
    if starts_at <= release:
        return True  # later would be too late to be of use
    return notice.urgent and starts_at <= now + URGENT_WINDOW


@contextmanager
def _claimed(
    kind: str,
    batch_id: str,
    notice: Notice,
    users: Mapping[int, User],
    user_ids: list[int],
    switch: str,
    destinations: Mapping[int, Any],
) -> Iterator[tuple[_Claim, list[User]]]:
    """Recheck, claim and hold. Yields the claim and whom to send to now.

    Every read is made before the claim, so a database error in one retries the
    task with nothing claimed."""
    refused: dict[str, list[int]] = defaultdict(list)
    for pk in user_ids:
        reason = _why_not(users.get(pk), switch, destinations.get(pk))
        if reason is not None:
            refused[reason].append(pk)
    now = timezone.now()
    held = {
        pk: release
        for pk, release in pacing.quiet_releases(user_ids, now).items()
        if not _goes_now(notice, release, now)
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


def _send_to_device(fcm: Any, user_id: int, token: str, notice: Notice) -> _Result:
    """One FCM send. A dead token is forgotten. Logs the error's type only."""
    data = {"type": "event_notice", "event_slug": notice.slug, "kind": notice.kind}
    try:
        core_fcm.send_fcm_message(
            fcm, token, data, (notice.title, notice.body), notice_key(notice.slug)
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
    notice = _read_notice(kind, batch_id, recipient_ids)
    if notice is None:
        return
    fcm = get_fcm_client()
    users = User.objects.in_bulk(recipient_ids)
    tokens = device_tokens_for_users(recipient_ids)
    with _claimed(
        kind,
        batch_id,
        notice,
        users,
        recipient_ids,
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
            result = _push_to_member(fcm, user.pk, tokens[user.pk], notice, claim)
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
    fcm: Any, user_id: int, tokens: list[str], notice: Notice, claim: _Claim
) -> _Result:
    """Push to one member's devices and record the outcome. A device that failed
    for now while another got the push, or never can, retries alone: nobody who
    has the notice gets it twice."""
    results: dict[str, _Result] = {}
    out_of_time: SoftTimeLimitExceeded | None = None
    for token in tokens:
        try:
            results[token] = _send_to_device(fcm, user_id, token, notice)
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
        _hand_off(user_id, again, notice)
        if out_of_time:
            raise out_of_time
        return _Result.SENT
    if again:
        if len(again) < len(tokens) and _hand_off(user_id, again, notice):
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


def _hand_off(user_id: int, tokens: list[str], notice: Notice) -> bool:
    """Give each device its own retry. False when the broker took none."""
    accepted = False
    for token in tokens:
        try:
            send_event_push_to_device.delay(user_id, asdict(notice), token)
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


@shared_task(bind=True, max_retries=3, default_retry_delay=30, ignore_result=True)
def send_event_push_to_device(
    self: Any, user_id: int, payload: dict[str, Any], token: str
) -> None:
    """One device's retry, after its member's outbox row was finished. Rechecks,
    and is never held: another device may already have shown the notice."""
    from apps.core.firebase_config import get_fcm_client

    try:
        user = User.objects.filter(pk=user_id).first()
        mine = token in device_tokens_for_users([user_id]).get(user_id, [])
        if _why_not(user, "event_push_notifications", mine) is not None:
            return
        fcm = get_fcm_client()
        result = (
            _Result.TRANSIENT
            if fcm is None
            else _send_to_device(fcm, user_id, token, Notice.from_payload(payload))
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
    notice = _read_notice(kind, batch_id, recipient_ids)
    if notice is None:
        return
    users = User.objects.in_bulk(recipient_ids)
    browsers: dict[int, list[PushSubscription]] = defaultdict(list)
    for subscription in PushSubscription.objects.filter(
        user_id__in=recipient_ids, is_active=True
    ).select_related("user"):
        browsers[subscription.user_id].append(subscription)
    with (
        _claimed(
            kind,
            batch_id,
            notice,
            users,
            recipient_ids,
            "event_push_notifications",
            browsers,
        ) as (claim, sending),
        web_push_session() as session,
    ):
        for user in sending:
            _push_to_browsers(user.pk, browsers[user.pk], notice, claim, session)


def _push_to_browsers(
    user_id: int,
    subscriptions: list[PushSubscription],
    notice: Notice,
    claim: _Claim,
    session: Any,
) -> None:
    """Push to one member's browsers and record the outcome."""
    reached: list[int] = []
    try:
        for subscription in subscriptions:
            if NotificationService.send_web_push_notification(
                subscription,
                title=notice.title,
                body=notice.body,
                icon="/favicon.svg",
                badge="/favicon.svg",
                data={"url": f"/events/{notice.slug}", "event": "event_notice"},
                tag=notice_key(notice.slug),
                requests_session=session,
                mark_used=False,
            ):
                reached.append(subscription.pk)
    except SoftTimeLimitExceeded:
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
    notice = _read_notice(kind, batch_id, recipient_ids)
    if notice is None:
        return
    users = User.objects.in_bulk(recipient_ids)
    context = {
        "notice_title": notice.title,
        "notice_body": notice.body,
        "event_url": _event_url(notice.slug),
    }
    service = EmailService()
    with _claimed(
        kind,
        batch_id,
        notice,
        users,
        recipient_ids,
        "event_email_notifications",
        {pk: user.email for pk, user in users.items()},
    ) as (claim, sending):
        for user in sending:
            service.last_outcome = None
            sent = service.send_email(
                EmailType.EVENT_NOTICE,
                user,
                notice.title,
                "event_notice",
                dict(context),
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
