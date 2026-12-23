"""The public events API. A view checks the shape of a request and the
caller's permission, then makes one service call; the rules are in
``services``."""

import uuid
from datetime import date, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from django.core.validators import slug_re
from django.http import HttpResponse
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.cache import patch_vary_headers
from django.utils.translation import gettext_lazy as _
from rest_framework import generics
from rest_framework.exceptions import (
    NotAuthenticated,
    NotFound,
    ParseError,
    ValidationError,
)
from rest_framework.negotiation import BaseContentNegotiation
from rest_framework.parsers import JSONParser, MultiPartParser
from rest_framework.permissions import (
    SAFE_METHODS,
    AllowAny,
    IsAuthenticated,
    IsAuthenticatedOrReadOnly,
)
from rest_framework.renderers import JSONRenderer
from rest_framework.response import Response
from rest_framework.views import APIView

from ..calendar_file import build
from ..conf import get_setting
from ..images import replace_cover
from ..models import (
    CITY_KEY_MAX_LENGTH,
    Attendance,
    Event,
    EventCategory,
    EventDate,
    EventReport,
)
from ..places import COUNTRIES, REGIONS
from ..services import (
    EventData,
    EventError,
    cancel_date,
    cancel_event,
    clear_attendance,
    create_event,
    file_report,
    set_attendance,
    update_date,
    update_event,
)
from .pagination import AttendeePagination, DatePagination
from .permissions import CanCreateEvent, IsHostOrStaff, can_create, can_manage
from .queries import (
    city_options,
    cover_prefetch,
    date_cards,
    hidden_user_ids,
    member_relations,
    visible_events,
)
from .serializers import (
    MEMBER_CARD_SCHEMA,
    AttendanceInputSerializer,
    AttendanceStateSerializer,
    DateCardSerializer,
    DateInputSerializer,
    EventDateSerializer,
    EventDetailSerializer,
    EventErrorSerializer,
    EventInputSerializer,
    EventOptionsSerializer,
    ReportedSerializer,
    ReportInputSerializer,
    event_data,
    form_values,
    member_card,
    stored_values,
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


# The codes that mean the event is no longer in the state the write needs.
CONFLICTS = frozenset(
    {
        "not_live",
        "already_started",
        "event_over",
        "date_cancelled",
        "date_over",
        "edit_event_instead",
        "all_day_event",
    }
)
# What a member is shown for each code.
MESSAGES = {
    "invalid": _("Check this value."),
    "required": _("This is needed unless the event lasts all day."),
    "in_past": _("This is in the past."),
    "too_far_ahead": _("This is too far ahead."),
    "end_before_start": _("The end must be after the start."),
    "too_long": _("The event is too long."),
    "repeat_end_missing": _("Say when the repeat ends."),
    "repeat_too_long": _("An event can repeat for up to a year."),
    "first_date_not_in_rule": _("The first date is not one of the repeat days."),
    "unknown_timezone": _("Unknown time zone."),
    "not_live": _("This event has been cancelled or removed."),
    "already_started": _("This has already started."),
    "event_over": _("This event is over."),
    "date_cancelled": _("This date is cancelled."),
    "date_over": _("This date is over."),
    "edit_event_instead": _("Change the event's own times instead."),
    "all_day_event": _("An all-day event has no times to change."),
    "daily_limit": _("You have created too many events today."),
    "own_event": _("You cannot report your own event."),
}
# The services' field names that the API's inputs spell differently. ``start``
# and ``end`` each stand for two inputs; see ``input_name``.
INPUT_NAMES = {
    "start": "start_date",
    "end": "end_date",
    "until": "repeat.until",
    "interval": "repeat.interval",
    "weekdays": "repeat.weekdays",
}
EVENT_ERRORS = {code: EventErrorSerializer for code in (400, 401, 403, 404, 409)}


def input_name(
    error: EventError, data: EventData | None, stored: dict[str, Any] | None
) -> str | None:
    """The API's name for the input to correct. ``data`` is the form that was
    judged and ``stored``, for an edit, the values it replaces. Never raises,
    whatever the form holds."""
    if error.field is None:
        return None
    if data is None or error.field not in ("start", "end", "until"):
        return INPUT_NAMES.get(error.field, error.field)
    part = error.field
    if stored is not None:
        dates, times = _changed(data, stored)
        moved = dates | times
        all_day_switched = data.all_day != stored["all_day"]
        if (
            error.code == "in_past"
            and data.timezone != stored["timezone"]
            and not moved
            and not all_day_switched
            and _rule(data) == _stored_rule(stored)
        ):
            return "timezone"
        if part == "end" and "end" not in moved and "start" in moved:
            part = "start"  # The end stayed; the start ran into it.
        if part in times and part not in dates:
            return f"{part}_time"
        if part in dates and part not in times:
            return f"{part}_date"
        if part == "start" and not moved and all_day_switched:
            return "all_day"
    if part == "until":
        return INPUT_NAMES[part]
    if part == "end" and not data.all_day:
        # Which of the two is wrong on a new form, or when both changed.
        if error.code == "end_before_start" and data.start.date() == data.end.date():
            return "end_time"
        # "In the past" is only said once the zone has been loaded.
        if error.code == "in_past" and data.end.date() == _today(data.timezone):
            return "end_time"
    return f"{part}_date"


def _today(zone: str) -> date:
    return timezone.now().astimezone(ZoneInfo(zone)).date()


def _rule(data: EventData) -> tuple | None:
    rule = data.rule
    if rule is None:
        return None
    return (rule.interval, set(rule.weekdays), rule.until)


def _stored_rule(stored: dict[str, Any]) -> tuple | None:
    repeat = stored["repeat"]
    return repeat and (repeat["interval"], set(repeat["weekdays"]), repeat["until"])


def _changed(data: EventData, stored: dict[str, Any]) -> tuple[set[str], set[str]]:
    """Which of "start" and "end" have another date, and which another time."""
    dates, times = set(), set()
    for part, moment in (("start", data.start), ("end", data.end)):
        if data.all_day and part == "end":
            moment -= timedelta(minutes=1)  # As ``form_values`` reads it.
        if moment.date() != stored[f"{part}_date"]:
            dates.add(part)
        # An all-day form has no times.
        minute = moment.time().replace(second=0, microsecond=0)
        if not data.all_day and minute != stored[f"{part}_time"]:
            times.add(part)
    return dates, times


class JSONBodyParser(JSONParser):
    def parse(self, stream, media_type=None, parser_context=None):
        try:
            return super().parse(stream, media_type, parser_context)
        except RecursionError as error:  # DRF catches only ValueError.
            raise ParseError("JSON nested too deeply.") from error


def validated(serializer_class, request, **kwargs):
    if not isinstance(request.data, dict):
        raise ValidationError({"non_field_errors": ["Send a JSON object."]})
    serializer = serializer_class(data=request.data, **kwargs)
    serializer.is_valid(raise_exception=True)
    return serializer.validated_data


class EventsAPIMixin:
    # This API has no versions, so a host's versioning must not reject its
    # namespace.
    versioning_class = None
    parser_classes = [JSONBodyParser]
    # Added to the view's own permissions for a method that writes.
    write_permissions: tuple = ()
    # The form a create or an edit was judged on and the values an edit
    # replaces, for naming its fields.
    submitted: EventData | None = None
    stored: dict[str, Any] | None = None

    def get_permissions(self):
        # A mixin: the APIView it is mixed into supplies these methods.
        permissions = super().get_permissions()  # type: ignore[misc]
        if self.request.method not in SAFE_METHODS:  # type: ignore[attr-defined]
            permissions += [permission() for permission in self.write_permissions]
        return permissions

    def handle_exception(self, exc):
        # A date can be deleted by another edit between the lookup and the lock.
        if isinstance(exc, (Event.DoesNotExist, EventDate.DoesNotExist)):
            exc = NotFound()
        if not isinstance(exc, EventError):
            return super().handle_exception(exc)  # type: ignore[misc]
        if exc.code == "daily_limit":
            status = 429
        else:
            status = 409 if exc.code in CONFLICTS else 400
        field = input_name(exc, self.submitted, self.stored)
        message = str(MESSAGES.get(exc.code, MESSAGES["invalid"]))
        # The keys of the host's usual envelope, plus ``field``.
        body = {
            "error": True,
            "message": message,
            "code": exc.code,
            "field": field,
            "status_code": status,
        }
        if field is not None:
            body["errors"] = {field: [message]}
        return Response(body, status=status)

    def finalize_response(self, request, response, *args, **kwargs):
        """Nothing a signed-in viewer gets, nor any error, may be stored; and a
        cache must never hand a signed-out copy to a signed-in request."""
        response = super().finalize_response(request, response, *args, **kwargs)  # type: ignore[misc]
        if request.user.is_authenticated or response.status_code >= 400:
            response["Cache-Control"] = "private, no-store"
        patch_vary_headers(response, ("Cookie", "Authorization"))
        return response


class EventRouteMixin(EventsAPIMixin):
    """For the routes under one event. A removed event is 404 to everyone,
    before any question of who is asking."""

    def get_event(self) -> Event:
        event = get_object_or_404(visible_events(), slug=self.kwargs["slug"])  # type: ignore[attr-defined]
        self.check_object_permissions(self.request, event)  # type: ignore[attr-defined]
        return event

    def get_date(self, event: Event) -> EventDate:
        return get_object_or_404(event.dates, uuid=self.kwargs["date_uuid"])  # type: ignore[attr-defined]


def page_events():
    return (
        visible_events()
        .select_related("category", *member_relations("host"))
        .prefetch_related(cover_prefetch("cover"))
    )


def load_page(event: Any, viewer) -> Any:
    """Set what ``EventDetailSerializer`` reads beyond the event's own
    fields."""
    for name, value in form_values(event).items():
        setattr(event, name, value)
    event.can_edit = event.status == Event.LIVE and can_manage(viewer, event)
    event.has_reported = (
        viewer.is_authenticated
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


def page_response(request, event: Event, status: int = 200) -> Response:
    """The event page as it is now saved."""
    saved = load_page(get_object_or_404(page_events(), pk=event.pk), request.user)
    data = EventDetailSerializer(saved, context={"request": request}).data
    return Response(data, status=status)


def idempotency_key(request) -> uuid.UUID | None:
    raw = request.headers.get("Idempotency-Key")
    if raw is None:
        return None
    try:
        return uuid.UUID(raw)
    except ValueError as error:
        raise ValidationError({"Idempotency-Key": ["Use a UUID."]}) from error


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
    ),
    post=extend_schema(
        operation_id="events_create",
        summary="Publish an event",
        description=(
            "An Idempotency-Key holding a UUID makes a retry safe: the same key "
            "answers 200 with the first event."
        ),
        parameters=[
            OpenApiParameter("Idempotency-Key", uuid.UUID, location="header"),
        ],
        request=EventInputSerializer,
        responses={
            200: EventDetailSerializer,
            201: EventDetailSerializer,
            429: EventErrorSerializer,
            **{code: EventErrorSerializer for code in (400, 401, 403, 409)},
        },
    ),
)
class EventListView(EventsAPIMixin, generics.ListAPIView):
    permission_classes = [IsAuthenticatedOrReadOnly]
    write_permissions = (CanCreateEvent,)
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
        return rows.select_related(
            "event__category", *member_relations("event__host")
        ).prefetch_related(cover_prefetch("event__cover"))

    def post(self, request):
        key = idempotency_key(request)

        def form() -> EventData:
            self.submitted = event_data(validated(EventInputSerializer, request))
            return self.submitted

        event, created = create_event(request.user, form, client_key=key)
        return page_response(request, event, 201 if created else 200)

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
        options = {
            "can_create": can_create(viewer),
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
    ),
    patch=extend_schema(
        operation_id="events_partial_update",
        summary="Edit an event",
        description=(
            "The host or staff. Unsent fields are kept; repeat: null stops the "
            "repeat."
        ),
        request=EventInputSerializer,
        responses={200: EventDetailSerializer, **EVENT_ERRORS},
    ),
)
class EventDetailView(EventRouteMixin, generics.RetrieveAPIView):
    permission_classes = [IsAuthenticatedOrReadOnly]
    write_permissions = (IsHostOrStaff,)
    serializer_class = EventDetailSerializer
    lookup_field = "slug"

    def get_queryset(self):
        return page_events()

    def get_object(self):
        return load_page(super().get_object(), self.request.user)

    def patch(self, request, slug):
        event = self.get_event()
        changes = validated(EventInputSerializer, request, partial=True)

        def form(locked: Event) -> EventData:
            self.stored = stored_values(locked)
            self.submitted = event_data({**self.stored, **changes})
            return self.submitted

        update_event(event, form, actor=request.user)
        return page_response(request, event)


class EventCancelView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHostOrStaff]

    @extend_schema(
        operation_id="events_cancel",
        summary="Cancel an event",
        request=None,
        responses={200: EventDetailSerializer, **EVENT_ERRORS},
    )
    def post(self, request, slug):
        event = self.get_event()
        cancel_event(event, actor=request.user)
        return page_response(request, event)


class EventDateView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHostOrStaff]

    @extend_schema(
        operation_id="events_date_partial_update",
        summary="Change one date's times or note",
        description='Unsent values are kept; note: "" clears the note.',
        request=DateInputSerializer,
        responses={200: EventDateSerializer, **EVENT_ERRORS},
    )
    def patch(self, request, slug, date_uuid):
        row = self.get_date(self.get_event())
        changes = validated(DateInputSerializer, request, partial=True)
        update_date(
            row,
            start_time=changes.get("start_time"),
            end_time=changes.get("end_time"),
            note=changes.get("note"),
            actor=request.user,
        )
        saved = date_cards(request.user).get(pk=row.pk)
        return Response(EventDateSerializer(saved).data)


class EventDateCancelView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHostOrStaff]

    @extend_schema(
        operation_id="events_date_cancel",
        summary="Cancel one date",
        description="On an event that does not repeat, cancels the event.",
        request=None,
        responses={200: EventDetailSerializer, **EVENT_ERRORS},
    )
    def post(self, request, slug, date_uuid):
        event = self.get_event()
        cancel_date(self.get_date(event), actor=request.user)
        return page_response(request, event)


class EventAttendanceView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated]

    @extend_schema(
        operation_id="events_date_attendance_set",
        summary="Reply for one date",
        request=AttendanceInputSerializer,
        responses={
            200: AttendanceStateSerializer,
            **{code: EventErrorSerializer for code in (400, 401, 404, 409)},
        },
    )
    def put(self, request, slug, date_uuid):
        row = self.get_date(self.get_event())
        status = validated(AttendanceInputSerializer, request)["status"]
        set_attendance(row, request.user, status)
        return self._state(row)

    @extend_schema(
        operation_id="events_date_attendance_clear",
        summary="Withdraw a reply",
        request=None,
        responses={
            200: AttendanceStateSerializer,
            **{code: EventErrorSerializer for code in (401, 404, 409)},
        },
    )
    def delete(self, request, slug, date_uuid):
        row = self.get_date(self.get_event())
        clear_attendance(row, request.user)
        return self._state(row)

    def _state(self, row):
        saved = date_cards(self.request.user).get(pk=row.pk)
        return Response(AttendanceStateSerializer(saved).data)


class EventReportView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated]

    @extend_schema(
        operation_id="events_report",
        summary="Report an event",
        description="A second open report by the same member changes nothing.",
        request=ReportInputSerializer,
        responses={
            200: ReportedSerializer,
            201: ReportedSerializer,
            **{code: EventErrorSerializer for code in (400, 401, 404, 409)},
        },
    )
    def post(self, request, slug):
        event = self.get_event()
        data = validated(ReportInputSerializer, request)
        _report, created = file_report(
            event,
            request.user,
            reason=data["reason"],
            detail=data.get("detail", ""),
        )
        return Response({"reported": True}, status=201 if created else 200)


@extend_schema_view(
    put=extend_schema(
        operation_id="events_cover_set",
        summary="Set the cover photo",
        description=(
            "The host or staff. A JPEG, PNG, GIF or WebP, stored as a JPEG "
            "without any of its metadata; it replaces the old cover."
        ),
        request={
            "multipart/form-data": {
                "type": "object",
                "properties": {"image": {"type": "string", "format": "binary"}},
                "required": ["image"],
            }
        },
        responses={200: EventDetailSerializer, **EVENT_ERRORS},
    ),
    delete=extend_schema(
        operation_id="events_cover_delete",
        summary="Remove the cover photo",
        request=None,
        responses={200: EventDetailSerializer, **EVENT_ERRORS},
    ),
)
class EventCoverView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHostOrStaff]
    parser_classes = [MultiPartParser]

    def put(self, request, slug):
        event = self.get_event()
        upload = request.FILES.get("image")
        if upload is None:
            raise EventError("invalid", "image")
        replace_cover(event, upload, request.user)
        return page_response(request, event)

    def delete(self, request, slug):
        event = self.get_event()
        replace_cover(event, None, request.user)
        return page_response(request, event)


class AnyAcceptNegotiation(BaseContentNegotiation):
    """For a download: calendar apps and browsers ask for all sorts of types,
    and none of them is a reason to answer 406."""

    def select_parser(self, request, parsers):
        return parsers[0]

    def select_renderer(self, request, renderers, format_suffix=None):
        return renderers[0], renderers[0].media_type


class EventCalendarView(EventRouteMixin, APIView):
    permission_classes = [AllowAny]
    content_negotiation_class = AnyAcceptNegotiation
    renderer_classes = [JSONRenderer]  # For refusals; the file is not rendered.

    @extend_schema(
        operation_id="events_calendar",
        summary="Download as a calendar file",
        description=(
            "Every date that has not ended, cancelled ones marked as such; or "
            "with date, that one date whenever it is."
        ),
        parameters=[OpenApiParameter("date", uuid.UUID, description="A date's uuid.")],
        responses={(200, "text/calendar"): str, 404: EventErrorSerializer},
    )
    def get(self, request, slug):
        event = self.get_event()
        now = timezone.now()
        wanted = request.query_params.get("date")
        if wanted is None:
            rows = event.dates.filter(ends_at__gt=now)
        else:
            try:
                rows = event.dates.filter(uuid=uuid.UUID(wanted))
            except ValueError as error:
                raise NotFound from error
        dates = list(rows.order_by("starts_at", "id"))
        if not dates:
            raise NotFound
        template = get_setting("EVENT_URL_TEMPLATE")
        body = build(
            event,
            dates,
            event_url=template.replace("{slug}", event.slug),
            now=now,
        )
        response = HttpResponse(body, content_type="text/calendar; charset=utf-8")
        response["Content-Disposition"] = f'attachment; filename="{event.slug}.ics"'
        return response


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
            .select_related(*member_relations("user"))
        )

    def list(self, request, *args, **kwargs):
        replies = self.paginate_queryset(self.get_queryset())
        return self.get_paginated_response(
            [member_card(reply.user, request) for reply in replies]
        )
