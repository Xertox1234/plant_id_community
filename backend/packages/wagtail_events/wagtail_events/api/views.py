"""The public events API. A view checks the shape of a request and the
caller's permission, then makes one service call; the rules are in
``services``."""

import uuid
from datetime import datetime
from typing import Any

from django.core.validators import slug_re
from django.http import HttpResponse
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.cache import patch_vary_headers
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
from ..form_mapping import (
    MESSAGES,
    event_data,
    form_values,
    input_name,
    stored_values,
)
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
from ..schedule import scheduled_times
from ..services import (
    EventData,
    EventError,
    cancel_date,
    cancel_event,
    clear_attendance,
    create_event,
    file_report,
    restore_date,
    restore_event,
    set_attendance,
    update_date,
    update_event,
)
from .pagination import AttendeePagination, DatePagination
from .permissions import CanCreateEvent, IsHostOrStaff, can_create, can_manage
from .queries import (
    cancel_scope,
    city_options,
    cover_prefetch,
    date_cards,
    hidden_attendee_ids,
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
    EventDetailSerializer,
    EventErrorSerializer,
    EventInputSerializer,
    EventOptionsSerializer,
    EventPageDateSerializer,
    ReportedSerializer,
    ReportInputSerializer,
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
        "not_cancelled",
        "event_cancelled",
        "not_in_schedule",
    }
)
EVENT_ERRORS = {code: EventErrorSerializer for code in (400, 401, 403, 404, 409)}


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
    # Nor may a host's default filters read its query: they would sort by any
    # field a serializer names, stored or not. Here, so that no view forgets.
    filter_backends: list = []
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


def load_page(event: Any, viewer, wanted: uuid.UUID | None = None) -> Any:
    """Set what ``EventDetailSerializer`` reads beyond the event's own
    fields. ``wanted`` is a date to list even if it lies past the limits."""
    for name, value in form_values(event).items():
        setattr(event, name, value)
    # A cancelled event too: its details, though not its dates.
    event.can_edit = can_manage(viewer, event)
    event.has_reported = (
        viewer.is_authenticated
        and event.reports.filter(reporter=viewer, status=EventReport.OPEN).exists()
    )
    now = timezone.now()
    rows = date_cards(viewer).filter(event=event)
    upcoming = rows.filter(ends_at__gt=now).order_by("starts_at", "id")
    past = rows.filter(ends_at__lte=now).order_by("-starts_at", "-id")
    event.upcoming_dates = list(upcoming[:UPCOMING_DATES_LIMIT])
    event.upcoming_dates_count = len(event.upcoming_dates)
    if event.upcoming_dates_count == UPCOMING_DATES_LIMIT:  # There may be more.
        event.upcoming_dates_count = upcoming.count()
    event.past_dates = list(past[:PAST_DATES_LIMIT])
    # Its own query: the next one that is on may lie past the first 60.
    event.next_date = upcoming.filter(cancelled_at=None).first()
    if wanted is not None:
        add_date(event, rows, wanted, now)
    # Only a date still to end can come back, so the listed ones decide.
    event.can_restore = (
        event.can_edit
        and event.status == Event.CANCELLED
        and bool(event.upcoming_dates)
    )
    listed = [*event.upcoming_dates, *event.past_dates]
    if event.next_date is not None:
        listed.append(event.next_date)
    set_can_restore(event, listed, event.can_edit, now)
    event.cancel_scope = None
    if event.can_edit and event.status == Event.LIVE and event.next_date is not None:
        event.cancel_scope = cancel_scope(event, now)
    return event


def add_date(event: Any, rows, wanted: uuid.UUID, now: datetime) -> None:
    """List the event's date ``wanted`` too, if the limits left it out. It lies
    past the last one listed, so it goes at the end."""
    listed = [*event.upcoming_dates, *event.past_dates]
    full = (
        len(event.upcoming_dates) == UPCOMING_DATES_LIMIT
        or len(event.past_dates) == PAST_DATES_LIMIT
    )
    if not full or any(row.uuid == wanted for row in listed):
        return
    row = rows.filter(uuid=wanted).first()
    if row is not None:
        (event.upcoming_dates if row.ends_at > now else event.past_dates).append(row)


def set_can_restore(event: Event, rows: list, may_manage: bool, now: datetime) -> None:
    """Set ``can_restore`` on each date: whether ``restore_date`` would accept it
    from this viewer. The schedule is worked out once, and only if it matters."""
    off: set[EventDate] = set()
    if may_manage and event.status == Event.LIVE:
        off = {row for row in rows if row.cancelled_at and row.ends_at > now}
    days = scheduled_times(event) if off else {}
    for row in rows:
        row.can_restore = row in off and row.local_date in days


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
            "Cancelled dates, and those of hosts the viewer has hidden, appear only "
            "with mine or event."
        ),
        parameters=[
            OpenApiParameter("when", str, enum=["upcoming", "past"]),
            OpenApiParameter("category", str, description="A category's slug."),
            OpenApiParameter("city", str, description="A city key from the options."),
            OpenApiParameter(
                "event",
                str,
                description=(
                    "An event's slug: all the dates its page draws from, cancelled "
                    "ones too, each with can_restore. Empty for an event with no "
                    "page."
                ),
            ),
            OpenApiParameter(
                "mine",
                str,
                enum=["attending", "hosting"],
                description="Needs a signed-in viewer.",
            ),
        ],
        responses={
            200: DateCardSerializer(many=True),
            **{code: EventErrorSerializer for code in (400, 401, 404)},
        },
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
        event = self.request.query_params.get("event", "")
        if event and not slug_re.match(event):
            raise ValidationError({"event": "Not an event slug."})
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
        if event:
            rows = rows.filter(event__slug=event)
        if mine == "attending":
            # One reply per member and date, so the join adds no duplicates.
            rows = rows.filter(
                attendances__user=viewer, attendances__status=Attendance.ATTENDING
            )
        elif mine == "hosting":
            rows = rows.filter(event__host=viewer)
        elif not event:
            # One event's dates are its page's, which shows cancelled ones and
            # stays open whoever its host is.
            rows = rows.filter(cancelled_at=None).exclude(
                event__host_id__in=hidden_user_ids(viewer)
            )
        return rows.select_related(
            "event__category", *member_relations("event__host")
        ).prefetch_related(cover_prefetch("event__cover"))

    def paginate_queryset(self, queryset):
        rows = super().paginate_queryset(queryset)
        if rows and self.request.query_params.get("event"):
            event = rows[0].event  # Every row's.
            may_manage = can_manage(self.request.user, event)
            set_can_restore(event, rows, may_manage, timezone.now())
        return rows

    def post(self, request):
        return self.create(request)

    def create(self, request) -> Response:
        """Apart from ``post`` so that a host can add to it and keep the
        documentation of the operation."""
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
            "has_hosted": viewer.is_authenticated
            and visible_events().filter(host=viewer).exists(),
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
        parameters=[
            OpenApiParameter(
                "date",
                uuid.UUID,
                description=(
                    "A date's uuid: that date is listed even if it lies past the "
                    "first 60 upcoming or the last 10 past dates. Ignored if the "
                    "event has no such date."
                ),
            ),
        ],
        responses={200: EventDetailSerializer, 404: EventErrorSerializer},
    ),
    patch=extend_schema(
        operation_id="events_partial_update",
        summary="Edit an event",
        description=(
            "The host or staff. Unsent fields are kept; repeat: null stops the "
            "repeat. A cancelled event takes new details, but no new dates or times "
            "(409 event_cancelled)."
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
        try:
            wanted = uuid.UUID(self.request.query_params.get("date", ""))
        except ValueError:
            wanted = None
        return load_page(super().get_object(), self.request.user, wanted)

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


class EventRestoreView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHostOrStaff]

    @extend_schema(
        operation_id="events_restore",
        summary="Put a cancelled event back on",
        description=(
            "With the dates cancelled with it that have not ended. A date cancelled "
            "before that stays cancelled."
        ),
        request=None,
        responses={200: EventDetailSerializer, **EVENT_ERRORS},
    )
    def post(self, request, slug):
        event = self.get_event()
        restore_event(event, actor=request.user)
        return page_response(request, event)


class EventDateView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHostOrStaff]

    @extend_schema(
        operation_id="events_date_partial_update",
        summary="Change one date's times or note",
        description='Unsent values are kept; note: "" clears the note.',
        request=DateInputSerializer,
        responses={200: EventPageDateSerializer, **EVENT_ERRORS},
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
        # As the event's page shows it. Only who may manage gets here.
        set_can_restore(saved.event, [saved], True, timezone.now())
        return Response(EventPageDateSerializer(saved).data)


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


class EventDateRestoreView(EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHostOrStaff]

    @extend_schema(
        operation_id="events_date_restore",
        summary="Put a cancelled date back on",
        description=(
            "At the times the event now has on that day, unless the date had its own. "
            "Refused with 409 while the event is cancelled (event_cancelled) and when "
            "the day has left the schedule (not_in_schedule)."
        ),
        request=None,
        responses={200: EventDetailSerializer, **EVENT_ERRORS},
    )
    def post(self, request, slug, date_uuid):
        event = self.get_event()
        restore_date(self.get_date(event), actor=request.user)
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
            "members the viewer has hidden, or who have hidden the viewer, are left "
            "out. A host sees those they have hidden on their own event."
        ),
        responses={
            200: MEMBER_CARD_SCHEMA,
            **{code: EventErrorSerializer for code in (401, 404)},
        },
    )
)
class EventDateAttendeesView(EventsAPIMixin, generics.ListAPIView):
    permission_classes = [IsAuthenticated]
    pagination_class = AttendeePagination
    # The order of first replies. A reply's updated_at moves when it is sent
    # again, which would move a member while someone is paging.
    cursor_ordering = ("id",)

    def get_queryset(self):
        event = get_object_or_404(visible_events(), slug=self.kwargs["slug"])
        row = get_object_or_404(event.dates, uuid=self.kwargs["date_uuid"])
        return (
            row.attendances.filter(status=Attendance.ATTENDING)
            .exclude(user_id__in=hidden_attendee_ids(self.request.user, event))
            .select_related(*member_relations("user"))
        )

    def list(self, request, *args, **kwargs):
        replies = self.paginate_queryset(self.get_queryset())
        return self.get_paginated_response(
            [member_card(reply.user, request) for reply in replies]
        )
