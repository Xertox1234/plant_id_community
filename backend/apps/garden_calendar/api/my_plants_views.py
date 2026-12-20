"""My Plants API: the owner's own plants outside any garden bed.

One viewset for the web app and the phone. The service layer
(``services/my_plants.py``) does not check ownership, so every lookup here goes
through ``get_queryset()``, which is scoped to the requesting user: another
user's plant is a 404 on every action.
"""

from __future__ import annotations

from datetime import datetime, time, timedelta
from datetime import timezone as dt_timezone
from typing import Any, Dict, List

from apps.core.exceptions import get_request_id
from apps.core.openapi import RATE_LIMITED
from apps.core.ratelimit import ratelimit
from apps.plant_identification.constants import (
    FERTILIZING_DAYS_RANGE,
    WATERING_DAYS_RANGE,
)
from apps.plant_identification.scan_jobs import parse_utc_offset
from apps.plant_identification.scan_models import ScanJob
from django.db.models import Prefetch, QuerySet
from django.utils import timezone
from django.utils.decorators import method_decorator
from drf_spectacular.types import OpenApiTypes
from drf_spectacular.utils import OpenApiParameter, OpenApiResponse, extend_schema
from rest_framework import permissions, status, viewsets
from rest_framework.decorators import action
from rest_framework.exceptions import NotFound, ValidationError
from rest_framework.request import Request
from rest_framework.response import Response

from ..constants import (
    MY_PLANTS_ACTION_APPLIED,
    MY_PLANTS_REASON_ERROR,
    RATE_LIMIT_MY_PLANTS_FLUSH,
    RATE_LIMIT_MY_PLANTS_WRITE,
)
from ..models import CareLog, CareTask, Plant
from ..services import my_plants as service
from ..services.my_plants_outbox import OutboxUnavailable, process_user_outbox
from .audit_actor import AuditActorMixin
from .my_plants_serializers import (
    DoneRecentSerializer,
    DueTodayTaskSerializer,
    ErrorEnvelopeSerializer,
    FlushResponseSerializer,
    HealthInputSerializer,
    LogInputSerializer,
    LogResponseSerializer,
    MyPlantCardSerializer,
    MyPlantDetailSerializer,
    MyPlantListSerializer,
    PlantCreateSerializer,
    PlantEditSerializer,
    ScheduleInputSerializer,
)

TAG = "My Plants"
DONE_RECENT_DAYS = 7
DONE_RECENT_LIMIT = 50
# Fixed messages for the service's own range checks (the serializers catch the
# same bounds first); never an exception's text.
_BAD_STATUS = "Not a health status you can set by hand."
_BAD_WATERING = (
    f"Must be between {WATERING_DAYS_RANGE[0]} and {WATERING_DAYS_RANGE[1]}."
)
_BAD_FERTILIZING = (
    f"Must be 0 or between {FERTILIZING_DAYS_RANGE[0]} and {FERTILIZING_DAYS_RANGE[1]}."
)
_BAD_REQUEST = OpenApiResponse(ErrorEnvelopeSerializer, description="Invalid input")
_UNAVAILABLE = OpenApiResponse(
    ErrorEnvelopeSerializer,
    description="firebase_unavailable: the queued actions cannot be read now",
)
_NOT_FOUND = OpenApiResponse(
    ErrorEnvelopeSerializer, description="Not found, or not the requester's plant"
)


def _write_limit(method: str):
    return method_decorator(
        ratelimit(
            key="user", rate=RATE_LIMIT_MY_PLANTS_WRITE, method=method, block=True
        )
    )


_flush_limit = method_decorator(
    ratelimit(key="user", rate=RATE_LIMIT_MY_PLANTS_FLUSH, method="POST", block=True)
)


def _end_of_local_today(offset_minutes: int) -> datetime:
    """The UTC instant at which the client's current local day ends."""
    offset = timedelta(minutes=offset_minutes)
    local_now = timezone.now() + offset
    next_midnight = datetime.combine(
        local_now.date() + timedelta(days=1), time.min, tzinfo=dt_timezone.utc
    )
    return next_midnight - offset


class MyPlantViewSet(AuditActorMixin, viewsets.GenericViewSet):
    """The signed-in owner's My Plants."""

    # Actions under @method_decorator(ratelimit(...)): the OpenAPI hook documents
    # their 429 (plant_community_backend.api_schema).
    _throttled_actions = frozenset(
        {"create", "partial_update", "health", "schedule", "log", "remove", "flush"}
    )

    queryset = Plant.objects.none()
    permission_classes = [permissions.IsAuthenticated]
    lookup_field = "uuid"
    pagination_class = None
    filter_backends: list = []

    def get_permissions(self):
        # super() so any @action-level permission_classes still apply.
        return super().get_permissions()

    def get_serializer_class(self):
        if self.action == "list":
            return MyPlantListSerializer
        if self.action == "health":
            return HealthInputSerializer
        if self.action == "schedule":
            return ScheduleInputSerializer
        if self.action == "log":
            return LogInputSerializer
        if self.action == "partial_update":
            return PlantEditSerializer
        if self.action == "create":
            return PlantCreateSerializer
        return MyPlantDetailSerializer

    def get_queryset(self) -> QuerySet[Plant]:
        if getattr(self, "swagger_fake_view", False):
            return Plant.objects.none()
        user = self.request.user
        if self.action == "remove":
            # Removal alone also finds the owner's already-removed plants, so
            # a repeat (a retry, a double tap) answers 204 instead of 404.
            return Plant.objects.filter(owner=user, garden_bed__isnull=True)
        qs: QuerySet[Plant] = (
            service.my_plants_queryset(user)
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
            )
            .order_by("-created_at")
        )
        return qs

    # ------------------------------------------------------------------ reads

    @extend_schema(
        summary="List my plants and what is due today",
        tags=[TAG],
        parameters=[
            OpenApiParameter(
                "utc_offset_minutes",
                OpenApiTypes.INT,
                OpenApiParameter.QUERY,
                description="The client's UTC offset in minutes (clamped to "
                "+/-840); decides where 'today' ends. Default 0.",
            )
        ],
        responses={200: MyPlantListSerializer},
    )
    def list(self, request: Request) -> Response:
        plants: List[Plant] = list(self.filter_queryset(self.get_queryset()))
        end = _end_of_local_today(
            parse_utc_offset(request.query_params.get("utc_offset_minutes"))
        )
        due: List[Dict[str, Any]] = []
        for plant in plants:
            for task in plant.mp_tasks:  # type: ignore[attr-defined]
                if task.scheduled_date < end:
                    due.append(
                        {
                            "task_uuid": task.pk,
                            "plant_uuid": plant.pk,
                            "plant_name": plant.common_name,
                            "task_type": task.task_type,
                            "scheduled_date": task.scheduled_date,
                        }
                    )
        due.sort(key=lambda row: row["scheduled_date"])
        cards = MyPlantCardSerializer(plants, many=True, context={"request": request})
        # Last week's waterings and feedings of these plants, for the Done tab:
        # one query whatever the plant count.
        names = {plant.pk: plant.common_name for plant in plants}
        done = [
            {
                "log_uuid": row["uuid"],
                "plant_uuid": row["plant_id"],
                "plant_name": names[row["plant_id"]],
                "activity_type": row["activity_type"],
                "log_date": row["log_date"],
            }
            for row in CareLog.objects.filter(
                plant_id__in=list(names),
                activity_type__in=("watering", "fertilizing"),
                log_date__gte=timezone.now() - timedelta(days=DONE_RECENT_DAYS),
            )
            .order_by("-log_date")
            .values("uuid", "plant_id", "activity_type", "log_date")[:DONE_RECENT_LIMIT]
        ]
        return Response(
            {
                "due_today": DueTodayTaskSerializer(due, many=True).data,
                "done_recent": DoneRecentSerializer(done, many=True).data,
                "results": cards.data,
            }
        )

    @extend_schema(
        summary="One of my plants",
        tags=[TAG],
        responses={200: MyPlantDetailSerializer, 404: _NOT_FOUND},
    )
    def retrieve(self, request: Request, uuid=None) -> Response:
        return self._detail(self.get_object())

    # ----------------------------------------------------------------- writes

    @extend_schema(
        summary="Add a plant by name",
        description="Links the species when the scientific name matches a known "
        "one; never creates a species. Starts healthy with a watering schedule.",
        tags=[TAG],
        request=PlantCreateSerializer,
        responses={201: MyPlantDetailSerializer, 400: _BAD_REQUEST, 429: RATE_LIMITED},
    )
    @_write_limit("POST")
    def create(self, request: Request) -> Response:
        serializer = PlantCreateSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        plant = service.create_plant(request.user, **serializer.validated_data)
        response = self._detail(plant)
        response.status_code = status.HTTP_201_CREATED
        return response

    @extend_schema(
        summary="Edit a plant's name or notes",
        tags=[TAG],
        request=PlantEditSerializer,
        responses={
            200: MyPlantDetailSerializer,
            400: _BAD_REQUEST,
            404: _NOT_FOUND,
            429: RATE_LIMITED,
        },
    )
    @_write_limit("PATCH")
    def partial_update(self, request: Request, uuid=None) -> Response:
        plant = self.get_object()
        serializer = PlantEditSerializer(data=request.data, partial=True)
        serializer.is_valid(raise_exception=True)
        try:
            plant = service.edit_plant(plant, **serializer.validated_data)
        except service.PlantGone:
            raise NotFound() from None
        return self._detail(plant)

    @extend_schema(
        summary="Set a plant's health by hand",
        tags=[TAG],
        request=HealthInputSerializer,
        responses={
            200: MyPlantCardSerializer,
            400: _BAD_REQUEST,
            404: _NOT_FOUND,
            429: RATE_LIMITED,
        },
    )
    @action(detail=True, methods=["post"])
    @_write_limit("POST")
    def health(self, request: Request, uuid=None) -> Response:
        plant = self.get_object()
        serializer = HealthInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        try:
            service.set_health(plant, request.user, serializer.validated_data["status"])
        except service.PlantGone:
            raise NotFound() from None
        except ValueError:
            # Fixed text: an exception's message never reaches a response.
            raise ValidationError({"status": [_BAD_STATUS]}) from None
        return Response(
            MyPlantCardSerializer(
                self._fresh(plant), context=self.get_serializer_context()
            ).data
        )

    @extend_schema(
        summary="Change a plant's watering and feeding schedule",
        tags=[TAG],
        request=ScheduleInputSerializer,
        responses={
            200: MyPlantDetailSerializer,
            400: _BAD_REQUEST,
            404: _NOT_FOUND,
            429: RATE_LIMITED,
        },
    )
    @action(detail=True, methods=["patch"])
    @_write_limit("PATCH")
    def schedule(self, request: Request, uuid=None) -> Response:
        plant = self.get_object()
        serializer = ScheduleInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        try:
            service.set_schedule(plant, **serializer.validated_data)
        except service.PlantGone:
            raise NotFound() from None
        except service.InvalidWateringDays:
            raise ValidationError({"watering_days": [_BAD_WATERING]}) from None
        except service.InvalidFertilizingDays:
            raise ValidationError({"fertilizing_days": [_BAD_FERTILIZING]}) from None
        return self._detail(plant)

    @extend_schema(
        summary="Log a watering or feeding",
        tags=[TAG],
        request=LogInputSerializer,
        responses={
            201: LogResponseSerializer,
            400: _BAD_REQUEST,
            404: _NOT_FOUND,
            429: RATE_LIMITED,
        },
    )
    @action(detail=True, methods=["post"])
    @_write_limit("POST")
    def log(self, request: Request, uuid=None) -> Response:
        plant = self.get_object()
        serializer = LogInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        activity = serializer.validated_data["activity"]
        try:
            log = service.log_care(plant, request.user, activity)
        except service.PlantGone:
            raise NotFound() from None
        upcoming = (
            CareTask.objects.filter(
                plant=plant, task_type=activity, completed=False, skipped=False
            )
            .order_by("scheduled_date")
            .values_list("scheduled_date", flat=True)
            .first()
        )
        return Response(
            LogResponseSerializer(
                {"log_uuid": log.pk, "next_scheduled_date": upcoming}
            ).data,
            status=status.HTTP_201_CREATED,
        )

    @extend_schema(
        summary="Remove a plant",
        description="Erases the plant's scans and drops its pending tasks. "
        "Removing a plant that is already removed also answers 204.",
        tags=[TAG],
        request=None,
        responses={204: None, 404: _NOT_FOUND, 429: RATE_LIMITED},
    )
    @action(detail=True, methods=["post"])
    @_write_limit("POST")
    def remove(self, request: Request, uuid=None) -> Response:
        plant = self.get_object()
        if plant.is_active:
            service.remove_plant(plant, request.user)
        return Response(status=status.HTTP_204_NO_CONTENT)

    @extend_schema(
        summary="Apply my queued phone actions now",
        description="Reads the actions the phone queued in Firestore, applies "
        "each id once in client order and writes the outcome back. Actions "
        "that failed unexpectedly are left queued and are not listed.",
        tags=[TAG],
        request=None,
        responses={200: FlushResponseSerializer, 429: RATE_LIMITED, 503: _UNAVAILABLE},
    )
    @action(detail=False, methods=["post"], url_path="actions/flush")
    @_flush_limit
    def flush(self, request: Request) -> Response:
        # Not wrapped in a transaction: each action commits on its own.
        try:
            results = process_user_outbox(request.user)
        except OutboxUnavailable:
            body: Dict[str, Any] = {
                "error": True,
                "message": "Your queued changes cannot be read right now. "
                "Try again later.",
                "code": "firebase_unavailable",
                "status_code": status.HTTP_503_SERVICE_UNAVAILABLE,
            }
            request_id = get_request_id(request)
            if request_id:
                body["request_id"] = request_id
            return Response(body, status=status.HTTP_503_SERVICE_UNAVAILABLE)
        applied = sum(1 for r in results if r.status == MY_PLANTS_ACTION_APPLIED)
        rejected = [
            {"action_id": r.action_id, "reason": r.reason}
            for r in results
            if r.status != MY_PLANTS_ACTION_APPLIED
            and r.reason != MY_PLANTS_REASON_ERROR
        ]
        return Response(
            FlushResponseSerializer({"applied": applied, "rejected": rejected}).data
        )

    # ---------------------------------------------------------------- helpers

    def _fresh(self, plant: Plant) -> Plant:
        """The plant re-read with this view's prefetches, after a write.

        A 404 when it was removed after the write committed.
        """
        try:
            return self.get_queryset().get(pk=plant.pk)
        except Plant.DoesNotExist:
            raise NotFound() from None

    def _detail(self, plant: Plant) -> Response:
        return Response(
            MyPlantDetailSerializer(
                self._fresh(plant), context=self.get_serializer_context()
            ).data
        )
