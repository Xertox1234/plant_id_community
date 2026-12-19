"""The per-user Firestore mirror of My Plants.

Layout: ``users/{firebase_uid}/my_plants/{plant_uuid}``, one document per
active My Plants plant, holding the detail serializer's data. The mirror is a
read model for the app (offline lists, live updates); Postgres stays the
source of truth, and a rebuild makes the mirror match it exactly.
"""

from __future__ import annotations

import json
import logging
from typing import TYPE_CHECKING, Any, Callable, Dict, Iterable, List, Optional

from apps.core.firebase_config import get_firestore_client
from apps.plant_identification.scan_models import ScanJob
from django.contrib.auth import get_user_model
from django.core.serializers.json import DjangoJSONEncoder
from django.db.models import Prefetch, QuerySet
from django.utils import timezone

from ..api.my_plants_serializers import MyPlantDetailSerializer
from ..constants import (
    MIRROR_APPLIED_ACTIONS_LIMIT,
    MIRROR_APPLIED_ACTIONS_WINDOW,
    MIRROR_BATCH_SIZE,
    MIRROR_COLLECTION,
    MIRROR_SCHEMA_VERSION,
    MY_PLANTS_ACTION_APPLIED,
)
from ..models import CareLog, CareTask, MyPlantsAction, Plant
from .my_plants import my_plants_queryset

if TYPE_CHECKING:
    from apps.users.models import User

logger = logging.getLogger(__name__)


class MirrorUnavailable(Exception):
    """Firestore is not configured or could not be reached."""


def mirror_document(
    plant: Plant, *, applied_actions: Optional[List[str]] = None
) -> Dict[str, Any]:
    """The plant's mirror document: the detail data plus schema and time.

    Built with no request, so photo links are ``API_PUBLIC_URL`` + path. Only
    JSON-safe values (strings, numbers, bools, None, lists, dicts) are returned.
    ``applied_actions`` (the user's recently applied outbox action ids, see
    ``recent_applied_action_ids``) is written as given, or as an empty list.
    """
    data = MyPlantDetailSerializer(plant, context={"request": None}).data
    document: Dict[str, Any] = json.loads(json.dumps(data, cls=DjangoJSONEncoder))
    document["schema"] = MIRROR_SCHEMA_VERSION
    document["mirrored_at"] = timezone.now().isoformat()
    document["applied_actions"] = list(applied_actions or [])
    return document


def recent_applied_action_ids(user: "User") -> List[str]:
    """Ids of the user's outbox actions applied in the last
    ``MIRROR_APPLIED_ACTIONS_WINDOW``, newest first, at most
    ``MIRROR_APPLIED_ACTIONS_LIMIT``. Rejected actions are never listed."""
    since = timezone.now() - MIRROR_APPLIED_ACTIONS_WINDOW
    return list(
        MyPlantsAction.objects.filter(
            user=user, status=MY_PLANTS_ACTION_APPLIED, applied_at__gte=since
        )
        .order_by("-applied_at", "-pk")
        .values_list("action_id", flat=True)[:MIRROR_APPLIED_ACTIONS_LIMIT]
    )


def _mirror_queryset(user: "User") -> "QuerySet[Plant]":
    """Active plants with everything the detail serializer reads prefetched,
    so a rebuild costs a fixed number of queries however many plants exist."""
    queryset: "QuerySet[Plant]" = (
        my_plants_queryset(user)
        .select_related("plant_species__care_profile")
        .prefetch_related(
            "images",
            Prefetch(
                "care_tasks",
                queryset=CareTask.objects.filter(
                    completed=False, skipped=False
                ).order_by("scheduled_date"),
                to_attr="mp_tasks",
            ),
            Prefetch(
                "scans",
                queryset=ScanJob.objects.filter(decision="kept")
                .order_by("-created_at")
                .prefetch_related("images"),
                to_attr="mp_scans",
            ),
            Prefetch(
                "scans",
                queryset=ScanJob.objects.filter(
                    decision="undecided", status__in=("done", "degraded")
                ).order_by("-created_at"),
                to_attr="mp_undecided",
            ),
            Prefetch(
                "care_logs",
                queryset=CareLog.objects.order_by("-log_date"),
                to_attr="mp_logs",
            ),
        )
        .order_by("-created_at")
    )
    return queryset


def _commit_in_chunks(
    client: Any, operations: Iterable[Any], may_commit: Callable[[], bool]
) -> bool:
    """Run ``(kind, ref, doc)`` operations through batches of at most
    ``MIRROR_BATCH_SIZE`` writes. ``may_commit`` is asked before each commit;
    once it says no, nothing more is committed and this returns False."""
    batch = client.batch()
    pending = 0
    for kind, ref, doc in operations:
        if kind == "set":
            batch.set(ref, doc)
        else:
            batch.delete(ref)
        pending += 1
        if pending >= MIRROR_BATCH_SIZE:
            if not may_commit():
                return False
            batch.commit()
            batch = client.batch()
            pending = 0
    if pending:
        if not may_commit():
            return False
        batch.commit()
    return True


def _still_active(user_id: int) -> bool:
    """A fresh read: the account still exists and is active. An account
    deletion deactivates the user at request time and deletes the row before
    its Firestore erase, so either way a rebuild stops writing."""
    return get_user_model().objects.filter(pk=user_id, is_active=True).exists()


def rebuild_user_mirror(user: "User") -> tuple[int, int]:
    """Make the user's Firestore mirror match Postgres.

    Writes every active My Plants plant, and deletes every document in the
    user's collection whose id is not an active plant's uuid. Returns
    ``(written, deleted)``. A user with no ``firebase_uid`` has no mirror:
    returns ``(0, 0)`` without touching Firestore. Raises ``MirrorUnavailable``
    when there is no Firestore client.

    The account is re-read before every batch commit: once it is inactive or
    gone (an account deletion under way), the rebuild stops, commits nothing
    more and returns ``(0, 0)``, so it cannot re-create documents the
    deletion's Firestore erase removes.
    """
    uid = user.firebase_uid
    if not uid:
        return 0, 0
    client = get_firestore_client()
    if client is None:
        raise MirrorUnavailable("Firestore client unavailable")

    collection = client.collection("users").document(uid).collection(MIRROR_COLLECTION)
    # Listed BEFORE the plants are read: a document a concurrent change adds
    # after this listing is never in it, so it cannot be deleted as stale.
    existing = list(collection.list_documents())
    # Read BEFORE the plants: an action listed here committed before the plant
    # read, so every document that names it already shows its change. (Read
    # after, an action applied in between would be named by a document that
    # does not show it yet, and the phone would drop its overlay too early.)
    applied = recent_applied_action_ids(user)
    plants: List[Plant] = list(_mirror_queryset(user))
    active_ids = {str(plant.uuid) for plant in plants}

    operations: List[Any] = [
        (
            "set",
            collection.document(str(plant.uuid)),
            mirror_document(plant, applied_actions=applied),
        )
        for plant in plants
    ]
    stale = [ref for ref in existing if ref.id not in active_ids]
    operations.extend(("delete", ref, None) for ref in stale)

    if not _commit_in_chunks(client, operations, lambda: _still_active(user.pk)):
        logger.info(
            "[MY_PLANTS] Mirror rebuild stopped: account user=%s is inactive or "
            "gone",
            user.pk,
        )
        return 0, 0
    logger.info(
        "[MY_PLANTS] Rebuilt mirror: %d written, %d deleted", len(plants), len(stale)
    )
    return len(plants), len(stale)
