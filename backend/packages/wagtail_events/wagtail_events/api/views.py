"""The public, read-only events API."""

from django.core.validators import slug_re
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.cache import patch_vary_headers
from rest_framework import generics
from rest_framework.exceptions import NotAuthenticated, ValidationError
from rest_framework.permissions import AllowAny, IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from ..conf import resolve_callable
from ..models import (
    CITY_KEY_MAX_LENGTH,
    Attendance,
    Event,
    EventCategory,
    EventReport,
)
from ..places import COUNTRIES, REGIONS
from .pagination import AttendeePagination, DatePagination
from .queries import (
    city_options,
    cover_prefetch,
    date_cards,
    hidden_user_ids,
    visible_events,
)
from .serializers import (
    MEMBER_CARD_SCHEMA,
    DateCardSerializer,
    EventDetailSerializer,
    EventOptionsSerializer,
    member_card,
)

try:  # Schema annotations are optional — hosts without drf-spectacular still work.
    from drf_spectacular.utils import (
        OpenApiParameter,
        extend_schema,
        extend_schema_view,
    )
except ImportError:  # pragma: no cover
    # The stand-ins redefine the imported names; mypy flags each one.
    def extend_schema(**kwargs):  # type: ignore[misc]
        def decorator(fn):
            return fn

        return decorator

    def extend_schema_view(**kwargs):  # type: ignore[misc]
        def decorator(cls):
            return cls

        return decorator

    class OpenApiParameter:  # type: ignore[no-redef]  # noqa: N801
        def __init__(self, *args, **kwargs):
            pass


UPCOMING_DATES_LIMIT = 60
PAST_DATES_LIMIT = 10


class EventsAPIMixin:
    # This API has no versions, so a host's versioning must not reject its
    # namespace.
    versioning_class = None

    def finalize_response(self, request, response, *args, **kwargs):
        """Nothing a signed-in viewer gets, nor any error, may be stored; and a
        cache must never hand a signed-out copy to a signed-in request."""
        # A mixin: the APIView it is mixed into supplies finalize_response().
        response = super().finalize_response(request, response, *args, **kwargs)  # type: ignore[misc]
        if request.user.is_authenticated or response.status_code >= 400:
            response["Cache-Control"] = "private, no-store"
        patch_vary_headers(response, ("Cookie", "Authorization"))
        return response


@extend_schema_view(
    get=extend_schema(
        operation_id="events_list",
        summary="List event dates",
        description=(
            "One entry per date, so a weekly event appears once for each. Upcoming "
            "dates (not yet ended) come soonest first, past dates newest first. "
            "Cancelled dates appear only with mine."
        ),
        parameters=[
            OpenApiParameter("when", str, enum=["upcoming", "past"]),
            OpenApiParameter("category", str, description="A category's slug."),
            OpenApiParameter("city", str, description="A city key from the options."),
            OpenApiParameter(
                "mine",
                str,
                enum=["attending", "hosting"],
                description="Needs a signed-in viewer.",
            ),
        ],
    )
)
class EventListView(EventsAPIMixin, generics.ListAPIView):
    permission_classes = [AllowAny]
    pagination_class = DatePagination
    serializer_class = DateCardSerializer
    filter_backends: list = []

    @property
    def cursor_ordering(self):
        if self.request.query_params.get("when") == "past":
            return ("-starts_at", "-id")
        return ("starts_at", "id")

    def get_queryset(self):
        viewer = self.request.user
        when = self._choice("when", ("upcoming", "past")) or "upcoming"
        mine = self._choice("mine", ("attending", "hosting"))
        category = self.request.query_params.get("category", "")
        if category and not slug_re.match(category):
            raise ValidationError({"category": "Not a category slug."})
        city = self.request.query_params.get("city", "")
        if "\x00" in city or len(city) > CITY_KEY_MAX_LENGTH:
            raise ValidationError({"city": "Not a city key."})
        if mine and not viewer.is_authenticated:
            raise NotAuthenticated

        rows = date_cards(viewer)
        now = timezone.now()
        if when == "past":
            rows = rows.filter(ends_at__lte=now)
        else:
            rows = rows.filter(ends_at__gt=now)
        if category:
            rows = rows.filter(event__category__slug=category)
        if city:
            rows = rows.filter(event__city_key=city)
        if mine == "attending":
            # One reply per member and date, so the join adds no duplicates.
            rows = rows.filter(
                attendances__user=viewer, attendances__status=Attendance.ATTENDING
            )
        elif mine == "hosting":
            rows = rows.filter(event__host=viewer)
        else:
            rows = rows.filter(cancelled_at=None).exclude(
                event__host_id__in=hidden_user_ids(viewer)
            )
        return rows.select_related("event__category", "event__host").prefetch_related(
            cover_prefetch("event__cover")
        )

    def _choice(self, name, choices):
        value = self.request.query_params.get(name, "")
        if value and value not in choices:
            raise ValidationError({name: f"Use one of: {', '.join(choices)}."})
        return value


class EventOptionsView(EventsAPIMixin, APIView):
    permission_classes = [AllowAny]

    @extend_schema(
        operation_id="events_options",
        summary="Filter and form options",
        responses={200: EventOptionsSerializer},
    )
    def get(self, request):
        viewer = request.user
        can_create = viewer.is_authenticated
        hook = resolve_callable("CAN_CREATE")
        if can_create and hook is not None:
            can_create = bool(hook(viewer))
        options = {
            "can_create": can_create,
            "categories": EventCategory.objects.all(),
            "countries": [
                {
                    "code": code,
                    "name": name,
                    "regions": [
                        {"code": region, "name": label}
                        for region, label in REGIONS[code].items()
                    ],
                }
                for code, name in COUNTRIES.items()
            ],
            "cities": city_options(hidden_user_ids(viewer)),
        }
        return Response(EventOptionsSerializer(options).data)


@extend_schema_view(
    get=extend_schema(
        operation_id="events_retrieve",
        summary="An event and its dates",
        description="A cancelled event keeps its page; a removed one is 404.",
    )
)
class EventDetailView(EventsAPIMixin, generics.RetrieveAPIView):
    permission_classes = [AllowAny]
    serializer_class = EventDetailSerializer
    lookup_field = "slug"

    def get_queryset(self):
        return (
            visible_events()
            .select_related("category", "host")
            .prefetch_related(cover_prefetch("cover"))
        )

    def get_object(self):
        event = super().get_object()
        viewer = self.request.user
        signed_in = viewer.is_authenticated
        event.can_edit = (
            signed_in
            and event.status == Event.LIVE
            and (event.host_id == viewer.pk or viewer.is_staff)
        )
        event.has_reported = (
            signed_in
            and event.reports.filter(reporter=viewer, status=EventReport.OPEN).exists()
        )
        now = timezone.now()
        rows = date_cards(viewer).filter(event=event)
        upcoming = rows.filter(ends_at__gt=now).order_by("starts_at", "id")
        past = rows.filter(ends_at__lte=now).order_by("-starts_at", "-id")
        event.upcoming_dates = list(upcoming[:UPCOMING_DATES_LIMIT])
        event.past_dates = list(past[:PAST_DATES_LIMIT])
        # Its own query: the next one that is on may lie past the first 60.
        event.next_date = upcoming.filter(cancelled_at=None).first()
        return event


@extend_schema_view(
    get=extend_schema(
        operation_id="events_date_attendees",
        summary="Who is attending a date",
        description=(
            "Signed-in members only. Those attending, in the order they replied; "
            "members the viewer has hidden are left out."
        ),
        responses={200: MEMBER_CARD_SCHEMA},
    )
)
class EventDateAttendeesView(EventsAPIMixin, generics.ListAPIView):
    permission_classes = [IsAuthenticated]
    pagination_class = AttendeePagination
    filter_backends: list = []
    # The order of first replies. A reply's updated_at moves when it is sent
    # again, which would move a member while someone is paging.
    cursor_ordering = ("id",)

    def get_queryset(self):
        event = get_object_or_404(visible_events(), slug=self.kwargs["slug"])
        row = get_object_or_404(event.dates, uuid=self.kwargs["date_uuid"])
        return (
            row.attendances.filter(status=Attendance.ATTENDING)
            .exclude(user_id__in=hidden_user_ids(self.request.user))
            .select_related("user")
        )

    def list(self, request, *args, **kwargs):
        replies = self.paginate_queryset(self.get_queryset())
        return self.get_paginated_response(
            [member_card(reply.user, request) for reply in replies]
        )
