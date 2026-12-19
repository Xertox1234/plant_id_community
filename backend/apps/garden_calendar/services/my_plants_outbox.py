"""Pick up the phone's queued My Plants actions from Firestore.

The phone writes each action to ``users/{firebase_uid}/my_plants_actions/{id}``
with ``type`` (str), ``payload`` (map) and ``client_ts`` (timestamp); the doc
id is the action id. The flush endpoint and the beat sweep call
``process_user_outbox``, which applies the pending docs through
``apply_actions`` and writes the outcome back:

- applied: the doc is deleted;
- rejected: the doc is marked ``status: rejected`` with the reason and a
  server ``processed_at``, so the phone can show why; it is deleted after
  ``REJECTED_ACTION_KEEP_DAYS``;
- ``error`` (an unexpected failure, nothing stored): the doc is left as it
  is, so the next pickup retries it.

A doc whose id or fields cannot be applied at all (empty or over-long id,
non-string ``type``, non-map ``payload``, non-timestamp ``client_ts``) is
marked ``rejected/invalid_payload`` directly, with no audit row: handing it to
``apply_actions`` would either raise for the whole batch (the sort on
``client_ts``) or come back as ``error`` and be retried forever.

Never called inside a transaction: ``apply_actions`` must commit each action
on its own (see its module docstring).
"""

from __future__ import annotations

import logging
from datetime import datetime, timedelta
from datetime import timezone as dt_timezone
from functools import partial
from typing import TYPE_CHECKING, Any, Callable, Dict, List

from apps.core.firebase_config import get_firestore_client
from django.core.cache import cache
from django.utils import timezone
from firebase_admin import firestore
from google.api_core.exceptions import (
    DeadlineExceeded,
    GatewayTimeout,
    GoogleAPIError,
    InternalServerError,
    NotFound,
    PermissionDenied,
    ResourceExhausted,
    RetryError,
    ServiceUnavailable,
    TooManyRequests,
    Unauthenticated,
)
from google.auth.exceptions import GoogleAuthError

from ..constants import (
    ACTIONS_COLLECTION,
    MY_PLANTS_ACTION_APPLIED,
    MY_PLANTS_ACTION_ID_MAX_LENGTH,
    MY_PLANTS_ACTION_REJECTED,
    MY_PLANTS_REASON_ERROR,
    MY_PLANTS_REASON_INVALID_PAYLOAD,
    OUTBOX_LOCK_KEY,
    OUTBOX_LOCK_SECONDS,
    REJECTED_ACTION_KEEP_DAYS,
)
from .my_plants_actions import ActionResult, apply_actions

if TYPE_CHECKING:
    from apps.users.models import User

logger = logging.getLogger(__name__)


class OutboxUnavailable(Exception):
    """Firestore is not configured or could not be reached."""


class OutboxCallFailed(OutboxUnavailable):
    """One user's Firestore call failed in a way that says nothing about
    Firestore as a whole (``NotFound``, ``InvalidArgument``, ...).

    A subclass, so the flush endpoint still answers 503; the beat sweep logs
    it and goes on to the next owner instead of stopping for everyone.
    """


# Errors that mean Firestore itself is down, overloaded or refusing this
# server, so every later owner would fail the same way: the sweep stops on
# these. RetryError is the default retry giving up on a sustained outage;
# GoogleAuthError (refresh, transport), Unauthenticated and PermissionDenied
# are the server's credentials (the Admin SDK bypasses security rules, so a
# denial is project-wide, never one user's). Everything else (NotFound,
# InvalidArgument, FailedPrecondition, ...) is about one user's data.
_FIRESTORE_DOWN = (
    ServiceUnavailable,
    RetryError,
    DeadlineExceeded,
    InternalServerError,
    GatewayTimeout,
    ResourceExhausted,
    TooManyRequests,
    Unauthenticated,
    PermissionDenied,
    GoogleAuthError,
)


def _rejected_update(reason: str) -> Dict[str, Any]:
    return {
        "status": MY_PLANTS_ACTION_REJECTED,
        "reason": reason,
        "processed_at": firestore.SERVER_TIMESTAMP,
    }


def _action(doc_id: Any, data: Dict[str, Any]) -> Dict[str, Any] | None:
    """The ``apply_actions`` dict for a pending doc, or None when it is
    malformed. A naive ``client_ts`` is read as UTC."""
    action_type = data.get("type")
    payload = data.get("payload")
    client_ts = data.get("client_ts")
    if (
        not isinstance(doc_id, str)
        or not doc_id
        or len(doc_id) > MY_PLANTS_ACTION_ID_MAX_LENGTH
        or not isinstance(action_type, str)
        or not isinstance(payload, dict)
        or not isinstance(client_ts, datetime)
    ):
        return None
    if timezone.is_naive(client_ts):
        client_ts = client_ts.replace(tzinfo=dt_timezone.utc)
    return {
        "action_id": doc_id,
        "action_type": action_type,
        "payload": payload,
        "client_ts": client_ts,
    }


def _is_expired(data: Dict[str, Any], cutoff: datetime) -> bool:
    processed_at = data.get("processed_at")
    if not isinstance(processed_at, datetime):
        return False
    if timezone.is_naive(processed_at):
        processed_at = processed_at.replace(tzinfo=dt_timezone.utc)
    return processed_at < cutoff


def _write_back(user: "User", write: Callable[[], Any]) -> None:
    """Run one doc's write-back; a doc already gone (the account's Firestore
    data erased meanwhile, or the phone removed it) is skipped, not fatal, so
    it cannot stop the sweep for every later user."""
    try:
        write()
    except NotFound:
        logger.info(
            "[MY_PLANTS] Outbox doc for user=%s gone before its write-back", user.pk
        )


def _pick_up(user: "User", collection: Any) -> List[ActionResult]:
    cutoff = timezone.now() - timedelta(days=REJECTED_ACTION_KEEP_DAYS)
    actions: List[Dict[str, Any]] = []
    refs: Dict[str, Any] = {}
    results: List[ActionResult] = []
    expired: List[Any] = []

    for doc in collection.stream():
        data = doc.to_dict() or {}
        if "status" not in data:
            action = _action(doc.id, data)
            if action is None:
                _write_back(
                    user,
                    partial(
                        doc.reference.update,
                        _rejected_update(MY_PLANTS_REASON_INVALID_PAYLOAD),
                    ),
                )
                results.append(
                    ActionResult(
                        str(doc.id),
                        MY_PLANTS_ACTION_REJECTED,
                        MY_PLANTS_REASON_INVALID_PAYLOAD,
                    )
                )
                continue
            actions.append(action)
            refs[doc.id] = doc.reference
        elif data.get("status") == MY_PLANTS_ACTION_REJECTED and _is_expired(
            data, cutoff
        ):
            expired.append(doc.reference)

    for result in apply_actions(user, actions):
        ref = refs[result.action_id]
        if result.reason == MY_PLANTS_REASON_ERROR:
            # Nothing was stored: leave the doc for the next pickup.
            pass
        elif result.status == MY_PLANTS_ACTION_APPLIED:
            _write_back(user, ref.delete)
        else:
            _write_back(user, partial(ref.update, _rejected_update(result.reason)))
        results.append(result)

    for ref in expired:
        _write_back(user, ref.delete)

    if results or expired:
        logger.info(
            "[MY_PLANTS] Outbox pickup user=%s: %d actions, %d old rejections removed",
            user.pk,
            len(results),
            len(expired),
        )
    return results


def process_user_outbox(user: "User") -> List[ActionResult]:
    """Apply the user's pending Firestore actions and write the outcome back.

    Returns ``[]`` for a user with no ``firebase_uid`` or an inactive one
    (an account pending deletion: its Firestore data is being erased), and
    when another
    pickup for the same user holds the lock. Raises ``OutboxUnavailable``
    when there is no Firestore client, Firestore is unavailable or a call gives
    up retrying, or its credentials cannot be refreshed; any other failed
    Firestore call raises its subclass ``OutboxCallFailed``. The results
    include ``rejected/"error"`` entries, whose docs were left to retry.
    """
    uid = user.firebase_uid
    if not uid or not user.is_active:
        return []
    client = get_firestore_client()
    if client is None:
        raise OutboxUnavailable("Firestore client unavailable")

    lock_key = OUTBOX_LOCK_KEY.format(user_id=user.pk)
    if not cache.add(lock_key, 1, OUTBOX_LOCK_SECONDS):
        return []
    try:
        collection = (
            client.collection("users").document(uid).collection(ACTIONS_COLLECTION)
        )
        try:
            return _pick_up(user, collection)
        except _FIRESTORE_DOWN as exc:
            raise OutboxUnavailable("Firestore unavailable") from exc
        except GoogleAPIError as exc:
            # GoogleAPIError, not GoogleAPICallError, so nothing that
            # subclasses only the base slips through as an unexpected error.
            raise OutboxCallFailed(type(exc).__name__) from exc
    finally:
        cache.delete(lock_key)
