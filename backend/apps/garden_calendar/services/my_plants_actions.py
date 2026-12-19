"""Apply the phone's queued My Plants actions: each id once, in client order.

The phone writes actions to its Firestore outbox while offline; the flush
endpoint and a beat sweep hand them here as dicts with ``action_id``,
``action_type``, ``payload`` and ``client_ts`` (an aware datetime). Each one is
validated with the same input serializer as its REST endpoint, its plant is
resolved through ``my_plants_queryset(user)`` (so another user's plant, or a
removed one, reads as ``plant_gone``), and the slice-1 service does the work.

Idempotency (the flush and the sweep may apply the same id at the same time):

1. A ``MyPlantsAction(user, action_id)`` row that already exists is the
   answer: its stored status and reason are returned and nothing runs.
2. Otherwise one ``transaction.atomic()`` block inserts that row FIRST, in a
   savepoint, and only then runs the service in a nested savepoint. A second
   caller with the same id blocks on the unique index behind the first's
   uncommitted row. When the first commits, the second's insert fails with
   ``IntegrityError``; it re-reads the now-committed row and returns the
   winner's result without running the service. When the first rolls back
   (an unexpected error), the second's insert goes through and it applies
   the action itself.
3. A rejection (``PlantGone``, an invalid payload, an unknown type, a scan
   that is missing, someone else's or not undecided) rolls back the service's
   savepoint, so no partial change survives, and the same row is updated to
   ``rejected`` with the reason before the block commits.
4. Any other exception rolls the whole block back, row included, and
   propagates: nothing is recorded, so a later flush retries the action.
   ``apply_actions`` logs it and reports ``rejected/"error"`` for that one.

The payload is never stored: plant names and notes stay out of the audit row.
Row-lock order is the services' own (Plant -> ScanJob -> CareTask); the
action row is not one of those tables, so taking it first adds no cycle.
That holds only because each ``apply_action`` commits on its own: never call
``apply_actions`` inside an outer transaction. Two overlapping batches in one
transaction each could hold a plant lock while waiting on the other's action
row, and deadlock. (``ATOMIC_REQUESTS`` is off in settings.)
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import datetime
from typing import Any, Dict, List, Literal, Optional, cast

from apps.plant_identification.scan_models import ScanJob
from apps.plant_identification.services.scan_keep import keep_scan
from celery.exceptions import SoftTimeLimitExceeded
from django.db import IntegrityError, transaction
from django.utils import timezone
from rest_framework import serializers

from ..api.my_plants_serializers import (
    HealthInputSerializer,
    LogInputSerializer,
    PlantEditSerializer,
    ScheduleInputSerializer,
)
from ..constants import (
    MY_PLANTS_ACTION_APPLIED,
    MY_PLANTS_ACTION_ID_MAX_LENGTH,
    MY_PLANTS_ACTION_REJECTED,
    MY_PLANTS_ACTION_TYPE_MAX_LENGTH,
    MY_PLANTS_LOG_BACKDATE_MAX,
    MY_PLANTS_REASON_ERROR,
    MY_PLANTS_REASON_INVALID_PAYLOAD,
    MY_PLANTS_REASON_NOT_UNDECIDED,
    MY_PLANTS_REASON_PLANT_GONE,
    MY_PLANTS_REASON_SCAN_NOT_FOUND,
    MY_PLANTS_REASON_UNKNOWN_TYPE,
)
from ..models import MyPlantsAction, Plant
from . import my_plants as service

logger = logging.getLogger(__name__)


_Status = Literal["applied", "rejected"]


@dataclass(frozen=True)
class ActionResult:
    action_id: str
    status: _Status
    reason: str = ""


class _Rejected(Exception):
    """The action cannot apply; ``reason`` is stored on its row."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


# The REST input serializers plus the plant (or scan) the action targets.
class _LogAction(LogInputSerializer):
    plant = serializers.UUIDField()


class _ScheduleAction(ScheduleInputSerializer):
    plant = serializers.UUIDField()


class _HealthAction(HealthInputSerializer):
    plant = serializers.UUIDField()


class _EditAction(PlantEditSerializer):
    plant = serializers.UUIDField()


class _RemoveAction(serializers.Serializer):
    plant = serializers.UUIDField()


class _KeepScanAction(serializers.Serializer):
    scan = serializers.UUIDField()


_SERIALIZERS: Dict[str, type[serializers.Serializer]] = {
    "log_care": _LogAction,
    "set_schedule": _ScheduleAction,
    "set_health": _HealthAction,
    "edit": _EditAction,
    "remove": _RemoveAction,
    "keep_scan": _KeepScanAction,
}


def _stored(user: Any, action_id: str) -> Optional[ActionResult]:
    row = (
        MyPlantsAction.objects.filter(user=user, action_id=action_id)
        .values_list("status", "reason")
        .first()
    )
    if row is None:
        return None
    status, reason = row
    return ActionResult(action_id, cast(_Status, status), reason)


def _validated(action_type: str, payload: Any) -> Dict[str, Any]:
    serializer_class = _SERIALIZERS.get(action_type)
    if serializer_class is None:
        raise _Rejected(MY_PLANTS_REASON_UNKNOWN_TYPE)
    serializer = serializer_class(data=payload)
    if not serializer.is_valid():
        raise _Rejected(MY_PLANTS_REASON_INVALID_PAYLOAD)
    return dict(serializer.validated_data)


def _keep_scan(user: Any, data: Dict[str, Any]) -> None:
    job = ScanJob.objects.filter(user=user, uuid=data["scan"]).first()
    if job is None:
        raise _Rejected(MY_PLANTS_REASON_SCAN_NOT_FOUND)
    if keep_scan(job) is None:
        raise _Rejected(MY_PLANTS_REASON_NOT_UNDECIDED)


def _already_removed(user: Any, plant_uuid: Any) -> bool:
    """The user's own My Plants plant exists but was removed. A uuid that was
    never theirs stays ``plant_gone``, so a forged one never reads as applied."""
    return Plant.objects.filter(
        pk=plant_uuid, owner=user, garden_bed__isnull=True, is_active=False
    ).exists()


def _logged_at(client_ts: datetime) -> datetime:
    """The action's tap time, clamped to ``[now - MY_PLANTS_LOG_BACKDATE_MAX,
    now]``: a watering queued offline keeps its time, but a wrong phone clock
    can neither date it in the future nor push it far back."""
    now = timezone.now()
    return min(max(client_ts, now - MY_PLANTS_LOG_BACKDATE_MAX), now)


def _run(user: Any, action_type: str, payload: Any, client_ts: datetime) -> None:
    """Do the action's work, or raise ``_Rejected``."""
    data = _validated(action_type, payload)
    if action_type == "keep_scan":
        _keep_scan(user, data)
        return
    plant_uuid = data.pop("plant")
    plant: Optional[Plant] = (
        service.my_plants_queryset(user).filter(pk=plant_uuid).first()
    )
    if plant is None:
        if action_type == "remove" and _already_removed(user, plant_uuid):
            # The owner's intent is already true; REST answers 204 here too.
            return
        raise _Rejected(MY_PLANTS_REASON_PLANT_GONE)
    try:
        if action_type == "log_care":
            service.log_care(
                plant, user, data["activity"], logged_at=_logged_at(client_ts)
            )
        elif action_type == "set_schedule":
            service.set_schedule(plant, **data)
        elif action_type == "set_health":
            service.set_health(plant, user, data["status"])
        elif action_type == "edit":
            service.edit_plant(plant, **data)
        elif action_type == "remove":
            service.remove_plant(plant, user)
    except service.PlantGone:
        raise _Rejected(MY_PLANTS_REASON_PLANT_GONE) from None
    except (service.InvalidWateringDays, service.InvalidFertilizingDays):
        # The serializer checks the same bounds first; kept as a backstop.
        raise _Rejected(MY_PLANTS_REASON_INVALID_PAYLOAD) from None


def apply_action(
    user: Any,
    action_id: str,
    action_type: str,
    payload: Any,
    client_ts: datetime,
) -> ActionResult:
    """Apply one action once; a replay returns the stored result.

    Raises ``ValueError`` for an ``action_id`` that cannot be stored (empty or
    longer than ``MY_PLANTS_ACTION_ID_MAX_LENGTH``). Any unexpected exception
    propagates with nothing recorded. See the module docstring.
    """
    if (
        not isinstance(action_id, str)
        or not action_id
        or len(action_id) > MY_PLANTS_ACTION_ID_MAX_LENGTH
    ):
        raise ValueError("action_id must be 1 to 64 characters")
    stored = _stored(user, action_id)
    if stored is not None:
        return stored
    with transaction.atomic():
        try:
            with transaction.atomic():
                row = MyPlantsAction.objects.create(
                    user=user,
                    action_id=action_id,
                    action_type=str(action_type)[:MY_PLANTS_ACTION_TYPE_MAX_LENGTH],
                    client_ts=client_ts,
                    status=MY_PLANTS_ACTION_APPLIED,
                )
        except IntegrityError:
            # A concurrent apply of the same id committed first.
            stored = _stored(user, action_id)
            if stored is None:
                raise
            return stored
        try:
            with transaction.atomic():
                _run(user, action_type, payload, client_ts)
        except _Rejected as rejected:
            row.status = MY_PLANTS_ACTION_REJECTED
            row.reason = rejected.reason
            row.save(update_fields=["status", "reason"])
            return ActionResult(action_id, MY_PLANTS_ACTION_REJECTED, rejected.reason)
    return ActionResult(action_id, MY_PLANTS_ACTION_APPLIED)


def apply_actions(user: Any, actions: List[Dict[str, Any]]) -> List[ActionResult]:
    """Apply a batch in ``(client_ts, action_id)`` order.

    One action's rejection or failure never stops the rest: an unexpected
    exception is logged and reported as ``rejected/"error"`` (nothing stored,
    so a later flush retries it). A Celery soft time limit is re-raised, not
    swallowed: the sweep must stop and free its locks before the hard kill.
    """
    results: List[ActionResult] = []
    for action in sorted(actions, key=lambda a: (a["client_ts"], a["action_id"])):
        action_id = action["action_id"]
        try:
            results.append(
                apply_action(
                    user,
                    action_id,
                    action["action_type"],
                    action["payload"],
                    action["client_ts"],
                )
            )
        except SoftTimeLimitExceeded:
            raise
        except Exception:
            logger.exception(
                "[MY_PLANTS] action %s (%s) failed for user=%s",
                action_id,
                action.get("action_type"),
                getattr(user, "pk", None),
            )
            results.append(
                ActionResult(
                    str(action_id), MY_PLANTS_ACTION_REJECTED, MY_PLANTS_REASON_ERROR
                )
            )
    return results
