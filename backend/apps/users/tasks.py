"""Celery tasks for account mail (todo 447 item 11).

Registration, verification and account-link requests used to send SMTP
inline, so a slow mail server (``EMAIL_TIMEOUT=30``) held the request open.
Each view now queues one of these after its transaction commits
(``email_verification.enqueue_on_commit``).

Every task takes a user pk and re-reads the account, so it acts on the state
at send time: a verification mail for an address confirmed in the meantime is
dropped. ``EmailService`` returns False instead of raising, so a failed send
is retried here with ``self.retry``; each attempt is logged, and the last
failure is logged as an error. A retry only follows a send that reported
failure, so a delivered mail is never sent twice.
"""

import logging

import sentry_sdk
from celery import shared_task
from django.contrib.auth import get_user_model
from django.db import OperationalError

from . import constants

logger = logging.getLogger(__name__)

_TASK_OPTIONS = dict(
    bind=True,
    autoretry_for=(OperationalError,),
    retry_backoff=constants.ACCOUNT_MAIL_RETRY_DELAY,
    max_retries=constants.ACCOUNT_MAIL_MAX_RETRIES,
    ignore_result=True,
)


def _load_user(user_id):
    User = get_user_model()
    user = User.objects.filter(pk=user_id).first()
    if user is None:
        logger.info(f"[EMAIL] Account {user_id} is gone; mail dropped")
    return user


def _address_suppressed(user) -> bool:
    """The provider hard-bounced this address (todo 625): the mail is dropped
    for good, never retried. Only the send is skipped; the flow that asked
    for it (allowance, lockout, its response) already ran unchanged."""
    from apps.core.email_feedback import is_suppressed

    if is_suppressed(user.email, optional=False):
        logger.info(f"[EMAIL] Account {user.pk}'s address is suppressed; mail dropped")
        return True
    return False


def _release(rows):
    """Hand claimed rows back untouched, without raising: a row left claimed
    is re-driven after its lease, the documented at-least-once window."""
    from apps.core import delivery

    try:
        delivery.release(rows)
    except OperationalError:
        logger.warning("[EMAIL] Could not release a claimed mail row")


def _retry_or_give_up(task, kind, user_id):
    """Retry a send that reported failure, with backoff; log the final one."""
    if task.request.retries >= task.max_retries:
        logger.error(
            f"[EMAIL] {kind} mail for account {user_id} failed after "
            f"{task.request.retries + 1} attempts; giving up"
        )
        return
    logger.warning(f"[EMAIL] {kind} mail for account {user_id} failed; retrying")
    raise task.retry(
        countdown=constants.ACCOUNT_MAIL_RETRY_DELAY * 2**task.request.retries
    )


@shared_task(**_TASK_OPTIONS)
def send_verification_email_task(self, user_id: int) -> None:
    """Send the verification mail ``send_verification_email`` recorded.

    Outbox (todo 619): the task claims the account's pending
    ``verification_email`` row before sending and records the outcome, so a
    duplicate task (a re-drive racing a slow first enqueue) finds nothing
    to claim and sends nothing. A failed send goes back to pending and is
    retried here with backoff, and by reconciliation if this task's own
    retry is lost; the last failure is terminal. An account with no row at
    all was queued before the outbox existed and is sent as before.
    """
    from apps.core import delivery

    from .email_verification import deliver_verification_email, is_email_verified

    kind = delivery.Kind.VERIFICATION_EMAIL
    user = _load_user(user_id)
    if user is None:
        return
    # Every read before the claim (todo 652): an OperationalError autoretry
    # must never find this run's own claim in its way and drop the mail as
    # a duplicate until the lease runs out.
    not_needed = not user.email or is_email_verified(user)
    address_suppressed = not not_needed and _address_suppressed(user)
    intent = delivery.claim_one(kind, recipient_id=user_id)
    if intent is None and delivery.has_any(kind, user_id):
        logger.info(
            f"[EMAIL] Verification mail for account {user_id} already sent or "
            f"in progress; duplicate dropped"
        )
        return
    rows = [intent.pk] if intent is not None else []
    if not_needed:
        delivery.mark_suppressed(rows, "not_needed")
        return
    if address_suppressed:
        delivery.mark_suppressed(rows, "address_suppressed")
        return
    try:
        sent = deliver_verification_email(user)
    except OperationalError:
        # Raised before the send (deliver_verification_email swallows the
        # send's own errors): hand the row back so the autoretry can claim
        # it, then let the autoretry run.
        _release(rows)
        raise
    if sent:
        delivery.mark_sent(rows)
        return
    if self.request.retries >= self.max_retries:
        delivery.mark_failed(rows, "send_failed")
    else:
        delivery.mark_retry(rows, "send_failed")
    _retry_or_give_up(self, "Verification", user_id)


def redrive_verification_emails(rows) -> None:
    """Reconciliation's redriver (todo 619): re-enqueue the task for each
    account with a due verification row. Charges no allowance."""
    for row in rows:
        send_verification_email_task.delay(row.recipient_id)


@shared_task(**_TASK_OPTIONS)
def send_lockout_email_task(self, user_id: int, intent_id: int | None = None) -> None:
    """Tell an account it was locked out (todo 619: off the login request).

    ``SecurityMonitor._lock_account`` enqueues this after the lockout is
    already enforced in the cache, so neither a slow SMTP server nor a
    broker outage changes what a login answers. The details (attempt count,
    client IPs, lock time) are read from the lockout record in the cache,
    never carried in the task's arguments: a lockout that has already
    expired has nothing left to warn about, and the mail is dropped. A
    failed send is retried with backoff, then logged and dropped.
    ``intent_id`` is the outbox row reconciliation re-drives when the
    enqueue itself failed.
    """
    from apps.core import delivery
    from apps.core.constants import LOCKOUT_STATUS_KEY
    from apps.core.security import SecurityMonitor
    from django.core.cache import cache

    # Every read before the claim (todo 652, as in the verification task):
    # an OperationalError autoretry must never find this run's own claim in
    # its way and drop the mail until the lease runs out.
    user = _load_user(user_id)
    no_destination = user is None or not user.email
    lockout_data = (
        None
        if no_destination
        else cache.get(LOCKOUT_STATUS_KEY.format(username=user.username))
    )
    address_suppressed = bool(lockout_data) and _address_suppressed(user)
    # Claimed on every attempt, and put back to pending before each retry
    # (below): a row left CLAIMED across a retry countdown would be re-driven
    # by reconcile once its lease ran out, and both tasks would send.
    if intent_id is not None:
        if delivery.claim_one(intent_id=intent_id) is None:
            return  # another worker holds it, or it is finished
    rows = [intent_id] if intent_id is not None else []
    if no_destination:
        delivery.mark_suppressed(rows, "no_destination")
        return
    if not lockout_data:
        logger.info(f"[EMAIL] Lockout for account {user_id} is over; mail dropped")
        delivery.mark_suppressed(rows, "lockout_over")
        return
    if address_suppressed:
        delivery.mark_suppressed(rows, "address_suppressed")
        return
    from apps.core.email_feedback import SUPPRESSED

    # Catches every error itself, a DB fault included, and returns False:
    # that is retried below through mark_retry.
    result = SecurityMonitor._send_lockout_notification(user.username, lockout_data)
    if result is None:
        # Nobody to send to: the account or its address went away after the
        # check above. Finished, never retried (todo 652).
        delivery.mark_suppressed(rows, "no_destination")
        return
    if result == SUPPRESSED:
        delivery.mark_suppressed(rows, "address_suppressed")
        return
    if result:
        delivery.mark_sent(rows)
        return
    if self.request.retries >= self.max_retries:
        delivery.mark_failed(rows, "send_failed")
    else:
        delivery.mark_retry(rows, "send_failed")
    _retry_or_give_up(self, "Lockout", user_id)


def redrive_lockout_emails(rows) -> None:
    """Reconciliation's redriver (todo 619) for lockout mail whose enqueue
    failed."""
    for row in rows:
        send_lockout_email_task.delay(row.recipient_id, intent_id=row.pk)


@shared_task(**_TASK_OPTIONS)
def send_welcome_email_task(self, user_id: int) -> None:
    from apps.core.services.email_service import EmailService

    user = _load_user(user_id)
    if user is None or _address_suppressed(user):
        return
    if not EmailService().send_welcome_email(user):
        _retry_or_give_up(self, "Welcome", user_id)


@shared_task(**_TASK_OPTIONS)
def send_provider_linked_notice_task(self, user_id: int, provider: str) -> None:
    from .account_links import deliver_provider_linked_notice

    user = _load_user(user_id)
    if user is None or not user.email or _address_suppressed(user):
        return
    if not deliver_provider_linked_notice(user, provider):
        _retry_or_give_up(self, "Sign-in link notice", user_id)


@shared_task(**_TASK_OPTIONS)
def send_account_delete_link_task(self, user_id: int) -> None:
    """Email the account-deletion confirm link (Plan B task 6). The link is
    built here, not in the view, so the token never sits in the broker. An
    account deactivated meanwhile gets nothing. A retry builds a new link,
    which supersedes the one whose send failed."""
    from .deletion_links import deliver_deletion_link

    user = _load_user(user_id)
    if user is None or not user.is_active or not user.email:
        return
    if _address_suppressed(user):
        return
    if not deliver_deletion_link(user):
        _retry_or_give_up(self, "Account deletion link", user_id)


@shared_task(
    bind=True,
    # Every erase step is recorded once it commits and skipped on a re-run,
    # and the Firebase calls are idempotent, so retrying ANY failure resumes
    # where it stopped. Without autoretry_for the backoff options are inert:
    # Task.retry() never reads them.
    autoretry_for=(Exception,),
    max_retries=constants.ACCOUNT_DELETE_MAX_RETRIES,
    retry_backoff=True,
    retry_backoff_max=constants.ACCOUNT_DELETE_RETRY_BACKOFF_MAX,
    soft_time_limit=constants.ACCOUNT_DELETE_SOFT_TIME_LIMIT,
    time_limit=constants.ACCOUNT_DELETE_TIME_LIMIT,
    ignore_result=True,
)
def delete_account_task(self, record_id: int) -> None:
    """Erase a deleted account (Plan B task 5), resumably.

    Runs the Django steps (events, forum, email, django), the Firebase steps
    (firestore, firebase_auth), then ``notified`` (the done email to the
    address saved on the record), and finally marks the record done and
    clears its address and uid. A re-run skips every recorded step, so a
    retry never repeats a deletion or sends a second email. On the last
    retry the failure goes to Sentry before it is re-raised.
    """
    from .deletion import (
        erase_django_data,
        erase_firebase_data,
        finish_deletion,
        notify_account_deleted,
    )
    from .models import DeletedAccount

    record = DeletedAccount.objects.filter(pk=record_id).first()
    if record is None:
        logger.warning(f"[ACCOUNT DELETE] deletion {record_id} not found; skipped")
        return
    if record.status == constants.DELETED_ACCOUNT_STATUS_DONE:
        return
    try:
        erase_django_data(record)
        erase_firebase_data(record)
        notify_account_deleted(record)
        finish_deletion(record)
    except Exception as exc:
        if self.request.retries >= self.max_retries:
            # The record id only: the exception's text could carry the
            # address or uid.
            logger.error(
                f"[ACCOUNT DELETE] deletion {record_id} failed after "
                f"{self.request.retries + 1} attempts: {type(exc).__name__}"
            )
            sentry_sdk.capture_exception(exc)
        else:
            logger.warning(
                f"[ACCOUNT DELETE] deletion {record_id} failed "
                f"({type(exc).__name__}); retrying"
            )
        raise
    logger.info(f"[ACCOUNT DELETE] deletion {record_id} done")


@shared_task(
    # Every part is idempotent (rows already deleted are not found again,
    # an erased post loses its hold, the deletion job skips recorded steps),
    # so a retry after a database error is safe.
    autoretry_for=(OperationalError,),
    retry_backoff=60,
    max_retries=2,
    soft_time_limit=constants.PRIVACY_PRUNE_SOFT_TIME_LIMIT,
    time_limit=constants.PRIVACY_PRUNE_TIME_LIMIT,
    ignore_result=True,
)
def privacy_retention_prune() -> None:
    """Beat entry ``privacy-retention-prune`` (Plan B task 8): 90-day
    retention, the release of held posts and events, stalled-deletion
    re-queue, the orphaned Firebase login prune, expired sessions, unreachable
    conversations, the text of removed private messages and the thinning of old
    deletion records (``apps.users.retention``).
    """
    from .retention import run_privacy_prune

    counts = run_privacy_prune()
    logger.info(
        "[PRIVACY PRUNE] retention=%s held_posts=%s held_events=%s stale_deletions=%s "
        "orphan_firebase_logins=%s sessions=%s conversations=%s "
        "removed_messages=%s deleted_accounts=%s",
        counts["retention"],
        counts["held_posts"],
        counts["held_events"],
        counts["stale_deletions"],
        counts["orphan_firebase_logins"],
        counts["sessions"],
        counts["conversations"],
        counts["removed_messages"],
        counts["deleted_accounts"],
    )
