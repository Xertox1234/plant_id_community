"""Serializers for the My Plants API.

A card is built from the plant row plus two prefetched lists the view attaches
(``mp_tasks``: pending care tasks, soonest first; ``mp_scans``: kept linked
scans, newest first, with their photos), so a list of plants costs a fixed
number of queries however many plants it holds.
"""

from __future__ import annotations

from typing import Any, Dict, List, Optional

from apps.plant_identification.api.scan_serializers import COVER_PHOTO_ORDER
from apps.plant_identification.constants import (
    FERTILIZING_DAYS_RANGE,
    WATERING_DAYS_RANGE,
)
from django.conf import settings
from django.db.models.functions import Coalesce
from django.urls import NoReverseMatch, reverse
from drf_spectacular.utils import extend_schema_field
from rest_framework import serializers

from ..constants import (
    HEALTH_LABELS_MY_PLANTS,
    MY_PLANTS_HAND_HEALTH,
    MY_PLANTS_HEALTH_HISTORY_LIMIT,
    MY_PLANTS_RECENT_CARE_LIMIT,
)
from ..models import CareLog, Plant

LOG_ACTIVITIES = ("watering", "fertilizing")


# --------------------------------------------------------------------- shapes


class HealthSerializer(serializers.Serializer):
    status = serializers.CharField()
    label = serializers.CharField()
    source = serializers.CharField(help_text="default, scan or manual")
    summary = serializers.CharField(allow_blank=True)
    updated_at = serializers.DateTimeField(allow_null=True)


class NextTaskSerializer(serializers.Serializer):
    # The CareTask's uuid: the phone claims its local reminder by it.
    uuid = serializers.UUIDField()
    task_type = serializers.CharField()
    scheduled_date = serializers.DateTimeField()


class DueTodayTaskSerializer(serializers.Serializer):
    task_uuid = serializers.UUIDField()
    plant_uuid = serializers.UUIDField()
    plant_name = serializers.CharField()
    task_type = serializers.CharField()
    scheduled_date = serializers.DateTimeField()


class CareProfileSuggestionSerializer(serializers.Serializer):
    watering_days = serializers.IntegerField()
    fertilizing_days = serializers.IntegerField(allow_null=True)


class CareSerializer(serializers.Serializer):
    watering_days = serializers.IntegerField(allow_null=True)
    fertilizing_days = serializers.IntegerField(allow_null=True)
    reminders_enabled = serializers.BooleanField()
    edited_by_owner = serializers.BooleanField()
    suggested = CareProfileSuggestionSerializer(allow_null=True)


class ConditionsSerializer(serializers.Serializer):
    light = serializers.CharField(allow_blank=True)
    temp_min_c = serializers.IntegerField(allow_null=True)
    temp_max_c = serializers.IntegerField(allow_null=True)
    humidity_min = serializers.IntegerField(allow_null=True)
    humidity_max = serializers.IntegerField(allow_null=True)


class RecentCareSerializer(serializers.ModelSerializer):
    class Meta:
        model = CareLog
        fields = ["uuid", "activity_type", "notes", "log_date"]
        read_only_fields = fields


class HealthHistorySerializer(serializers.Serializer):
    scan_uuid = serializers.UUIDField(allow_null=True, help_text="null for manual")
    finished_at = serializers.DateTimeField(
        allow_null=True,
        help_text="When this became the plant's health: a scan's keep time "
        "(its finish time for scans kept before keep times were recorded), "
        "or the hand edit's time",
    )
    status = serializers.CharField()
    label = serializers.CharField(
        help_text="The status in words, as the plant's own health label"
    )
    summary = serializers.CharField(allow_blank=True)
    source = serializers.ChoiceField(choices=["scan", "manual"])


class PendingRescanSerializer(serializers.Serializer):
    scan_uuid = serializers.UUIDField()
    created_at = serializers.DateTimeField()


class FlushRejectedSerializer(serializers.Serializer):
    action_id = serializers.CharField()
    reason = serializers.CharField()


class FlushResponseSerializer(serializers.Serializer):
    applied = serializers.IntegerField()
    rejected = FlushRejectedSerializer(many=True)


class ErrorEnvelopeSerializer(serializers.Serializer):
    error = serializers.BooleanField()
    message = serializers.CharField()
    code = serializers.CharField()
    status_code = serializers.IntegerField()
    request_id = serializers.CharField(required=False)
    errors = serializers.DictField(required=False)


# ---------------------------------------------------------------------- cards


def _absolute_url(request, path: str) -> str:
    """``path`` as an absolute URL.

    With a request: its own ``build_absolute_uri``. Without one (the Firestore
    mirror builds documents outside any request): ``API_PUBLIC_URL`` plus the
    path, or the path alone when that is unset.
    """
    if request is not None:
        url: str = request.build_absolute_uri(path)
        return url
    if path.startswith(("http://", "https://")):
        return path
    return f"{settings.API_PUBLIC_URL.rstrip('/')}{path}"


def scan_photo_url(request, job, role: str) -> str:
    """Absolute URL of a scan photo on the authenticated stream.

    The scan routes live in the ``plant_identification`` namespace beside this
    app's, so it is resolved from the live request's own namespace chain
    (docs/rules/api.md), never hardcoded. With no request (the mirror) the
    namespace chain is unknown, so the candidates are tried in turn.
    """
    kwargs = {"uuid": job.uuid, "role": role}
    match = getattr(request, "resolver_match", None)
    if request is not None:
        parents = list(match.namespaces[:-1]) if match else []
        path = reverse(
            ":".join([*parents, "plant_identification", "scans-photos"]),
            kwargs=kwargs,
        )
        return _absolute_url(request, path)
    for name in (
        "v1:plant_identification:scans-photos",
        "plant_identification:scans-photos",
    ):
        try:
            return _absolute_url(None, reverse(name, kwargs=kwargs))
        except NoReverseMatch:
            continue
    raise NoReverseMatch("scans-photos")


class MyPlantCardSerializer(serializers.ModelSerializer):
    photo_url = serializers.SerializerMethodField()
    health = serializers.SerializerMethodField()
    next_tasks = serializers.SerializerMethodField()
    added_at = serializers.DateTimeField(source="created_at", read_only=True)

    class Meta:
        model = Plant
        fields = [
            "uuid",
            "common_name",
            "scientific_name",
            "photo_url",
            "health",
            "next_tasks",
            "added_at",
        ]
        read_only_fields = fields

    @extend_schema_field(serializers.CharField(allow_null=True))
    def get_photo_url(self, plant: Plant) -> Optional[str]:
        """The plant's own photo; else its newest kept scan's best photo."""
        request = self.context.get("request")
        images = list(plant.images.all())
        chosen = next(
            (i for i in images if i.is_primary), images[0] if images else None
        )
        if chosen is not None and chosen.image:
            return _absolute_url(request, chosen.image.url)
        for job in getattr(plant, "mp_scans", ()):
            have = {i.role for i in job.images.all()}
            for role in COVER_PHOTO_ORDER:
                if role in have:
                    return scan_photo_url(request, job, role)
        return None

    @extend_schema_field(HealthSerializer)
    def get_health(self, plant: Plant) -> Any:
        return HealthSerializer(
            {
                "status": plant.health_status,
                "label": HEALTH_LABELS_MY_PLANTS.get(
                    plant.health_status, plant.health_status
                ),
                "source": plant.health_source,
                "summary": plant.health_summary,
                "updated_at": plant.health_updated_at,
            }
        ).data

    @extend_schema_field(NextTaskSerializer(many=True))
    def get_next_tasks(self, plant: Plant) -> Any:
        """The soonest pending task of each type."""
        seen: Dict[str, Dict[str, Any]] = {}
        for task in getattr(plant, "mp_tasks", ()):
            seen.setdefault(
                task.task_type,
                {
                    "uuid": task.uuid,
                    "task_type": task.task_type,
                    "scheduled_date": task.scheduled_date,
                },
            )
        return NextTaskSerializer(list(seen.values()), many=True).data


class DoneRecentSerializer(serializers.Serializer):
    log_uuid = serializers.UUIDField()
    plant_uuid = serializers.UUIDField()
    plant_name = serializers.CharField()
    activity_type = serializers.CharField()
    log_date = serializers.DateTimeField()


class MyPlantListSerializer(serializers.Serializer):
    due_today = DueTodayTaskSerializer(many=True)
    done_recent = DoneRecentSerializer(many=True)
    results = MyPlantCardSerializer(many=True)


def _health_from_scan(job) -> tuple[Optional[str], str]:
    """The health a kept diagnosis stands for, as ``apply_kept_diagnosis``
    reads it; ``(None, "")`` for a result that names no health."""
    diagnosis = (job.result or {}).get("diagnosis") or {}
    state = diagnosis.get("state")
    if state == "healthy":
        return "healthy", ""
    if state == "found":
        return "fair", (diagnosis.get("name") or "")[:200]
    return None, ""


class MyPlantDetailSerializer(MyPlantCardSerializer):
    care = serializers.SerializerMethodField()
    conditions = serializers.SerializerMethodField()
    notes = serializers.CharField(read_only=True)
    recent_care = serializers.SerializerMethodField()
    health_history = serializers.SerializerMethodField()
    pending_rescans = serializers.SerializerMethodField()

    class Meta(MyPlantCardSerializer.Meta):
        fields = [
            *MyPlantCardSerializer.Meta.fields,
            "notes",
            "care",
            "conditions",
            "recent_care",
            "health_history",
            "pending_rescans",
        ]
        read_only_fields = fields

    @staticmethod
    def _profile(plant: Plant):
        species = plant.plant_species
        return getattr(species, "care_profile", None) if species else None

    @extend_schema_field(CareSerializer)
    def get_care(self, plant: Plant) -> Any:
        pending = {
            t.task_type: t for t in reversed(list(getattr(plant, "mp_tasks", ())))
        }
        profile = self._profile(plant)
        return CareSerializer(
            {
                "watering_days": getattr(
                    pending.get("watering"), "recurrence_interval_days", None
                ),
                "fertilizing_days": getattr(
                    pending.get("fertilizing"), "recurrence_interval_days", None
                ),
                "reminders_enabled": plant.reminders_enabled,
                "edited_by_owner": plant.schedule_edited_by_owner,
                "suggested": (
                    {
                        "watering_days": profile.watering_days,
                        "fertilizing_days": profile.fertilizing_days,
                    }
                    if profile
                    else None
                ),
            }
        ).data

    @extend_schema_field(ConditionsSerializer(allow_null=True))
    def get_conditions(self, plant: Plant) -> Any:
        profile = self._profile(plant)
        if profile is None:
            return None
        return ConditionsSerializer(
            {
                "light": profile.light,
                "temp_min_c": profile.temp_min_c,
                "temp_max_c": profile.temp_max_c,
                "humidity_min": profile.humidity_min,
                "humidity_max": profile.humidity_max,
            }
        ).data

    @extend_schema_field(RecentCareSerializer(many=True))
    def get_recent_care(self, plant: Plant) -> Any:
        # ``mp_logs`` (newest first) is prefetched by the mirror so a rebuild
        # costs a fixed number of queries; the detail view reads one plant.
        prefetched = getattr(plant, "mp_logs", None)
        if prefetched is not None:
            logs = prefetched[:MY_PLANTS_RECENT_CARE_LIMIT]
        else:
            logs = CareLog.objects.filter(plant=plant).order_by("-log_date")[
                :MY_PLANTS_RECENT_CARE_LIMIT
            ]
        return RecentCareSerializer(logs, many=True).data

    @extend_schema_field(HealthHistorySerializer(many=True))
    def get_health_history(self, plant: Plant) -> Any:
        """Kept diagnoses plus hand-set health, newest first.

        A scan is dated by when it was kept, the moment it became the plant's
        health, so the newest entry matches the current health chip even when
        a hand edit came between the scan finishing and the keep.
        """
        entries: List[Dict[str, Any]] = []
        prefetched_scans = getattr(plant, "mp_scans", None)
        prefetched_logs = getattr(plant, "mp_logs", None)
        if prefetched_scans is not None and prefetched_logs is not None:
            scans: Any = sorted(
                (
                    (job.decided_at or job.finished_at or job.created_at, job)
                    for job in prefetched_scans
                    if job.mode == "diagnose" and job.status == "done"
                ),
                key=lambda pair: pair[0],
                reverse=True,
            )[:MY_PLANTS_HEALTH_HISTORY_LIMIT]
        else:
            scans = [
                (job.health_at, job)
                for job in plant.scans.filter(
                    mode="diagnose", status="done", decision="kept"
                )
                .annotate(health_at=Coalesce("decided_at", "finished_at", "created_at"))
                .order_by("-health_at")[:MY_PLANTS_HEALTH_HISTORY_LIMIT]
            ]
        for health_at, job in scans:
            status, summary = _health_from_scan(job)
            if status is None:
                continue
            entries.append(
                {
                    "scan_uuid": job.uuid,
                    "finished_at": health_at,
                    "status": status,
                    "label": HEALTH_LABELS_MY_PLANTS.get(status, status),
                    "summary": summary,
                    "source": "scan",
                }
            )
        if prefetched_logs is not None:
            manual = [
                log
                for log in prefetched_logs
                if log.activity_type == "observation"
                and log.notes.startswith("health:")
            ][:MY_PLANTS_HEALTH_HISTORY_LIMIT]
        else:
            manual = CareLog.objects.filter(  # type: ignore[assignment]
                plant=plant, activity_type="observation", notes__startswith="health:"
            ).order_by("-log_date")[:MY_PLANTS_HEALTH_HISTORY_LIMIT]
        for log in manual:
            hand_status = log.plant_health_after or log.notes[len("health:") :]
            entries.append(
                {
                    "scan_uuid": None,
                    "finished_at": log.log_date,
                    "status": hand_status,
                    "label": HEALTH_LABELS_MY_PLANTS.get(hand_status, hand_status),
                    "summary": "",
                    "source": "manual",
                }
            )
        entries.sort(key=lambda e: e["finished_at"], reverse=True)
        return HealthHistorySerializer(entries, many=True).data

    @extend_schema_field(PendingRescanSerializer(many=True))
    def get_pending_rescans(self, plant: Plant) -> Any:
        undecided = getattr(plant, "mp_undecided", None)
        if undecided is None:
            undecided = plant.scans.filter(
                decision="undecided", status__in=("done", "degraded")
            ).order_by("-created_at")
        return PendingRescanSerializer(
            [
                {"scan_uuid": job.uuid, "created_at": job.created_at}
                for job in undecided
            ],
            many=True,
        ).data


# ---------------------------------------------------------------------- input


class HealthInputSerializer(serializers.Serializer):
    status = serializers.ChoiceField(choices=list(MY_PLANTS_HAND_HEALTH))


class ScheduleInputSerializer(serializers.Serializer):
    watering_days = serializers.IntegerField(
        required=False,
        min_value=WATERING_DAYS_RANGE[0],
        max_value=WATERING_DAYS_RANGE[1],
    )
    fertilizing_days = serializers.IntegerField(
        required=False,
        min_value=0,
        max_value=FERTILIZING_DAYS_RANGE[1],
        help_text=f"0 ends feeding; otherwise {FERTILIZING_DAYS_RANGE[0]}-{FERTILIZING_DAYS_RANGE[1]}.",
    )
    reminders_enabled = serializers.BooleanField(required=False)

    def validate_fertilizing_days(self, value: int) -> int:
        low = FERTILIZING_DAYS_RANGE[0]
        if value != 0 and value < low:
            raise serializers.ValidationError(
                f"Must be 0 or between {low} and {FERTILIZING_DAYS_RANGE[1]}."
            )
        return value


class LogInputSerializer(serializers.Serializer):
    activity = serializers.ChoiceField(choices=list(LOG_ACTIVITIES))


class LogResponseSerializer(serializers.Serializer):
    log_uuid = serializers.UUIDField()
    next_scheduled_date = serializers.DateTimeField(allow_null=True)


class PlantEditSerializer(serializers.Serializer):
    common_name = serializers.CharField(required=False, max_length=200)
    notes = serializers.CharField(required=False, allow_blank=True, max_length=5000)


class PlantCreateSerializer(serializers.Serializer):
    common_name = serializers.CharField(max_length=200)
    scientific_name = serializers.CharField(
        required=False, allow_blank=True, max_length=200
    )
