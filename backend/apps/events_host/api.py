"""Rate-limited wrappers around the wagtail_events API views.

The package leaves throttling to the host; ``api_urls`` mounts these in place
of ``wagtail_events.api.urls``. Rates resolve through
``settings.EVENT_RATELIMITS`` at request time.
"""

import logging

from apps.core.openapi import RATE_LIMITED
from apps.core.ratelimit import client_ip_key, ratelimit
from apps.forum_host.api import spend_topic_create
from django.conf import settings
from django.utils.decorators import method_decorator
from django_ratelimit.exceptions import Ratelimited
from drf_spectacular.utils import OpenApiParameter, extend_schema, extend_schema_view
from rest_framework import serializers
from rest_framework.exceptions import APIException, ValidationError
from rest_framework.permissions import BasePermission, IsAuthenticated
from rest_framework.request import Request
from rest_framework.response import Response
from rest_framework.views import APIView
from wagtail_events.api import views as event_views
from wagtail_events.api.serializers import (
    EventDetailSerializer,
    EventErrorSerializer,
    EventInputSerializer,
)
from wagtail_events.form_mapping import MESSAGES
from wagtail_events.models import Event
from wagtail_events.services import EventError
from wagtail_forum.models import Forum
from wagtail_forum.services.topics import SlugUnavailable

from .constants import (
    DEFAULT_EVENT_RATELIMITS,
    THREAD_ERRORS,
    THREAD_NO_SLUG,
    THREAD_TOO_LONG,
)
from .models import EventThread
from .threads import ThreadRefused, discussion, forum_to_post_in, start_thread

logger = logging.getLogger(__name__)


def _rate(name):
    def resolve(group, request):
        overrides = getattr(settings, "EVENT_RATELIMITS", {})
        return {**DEFAULT_EVENT_RATELIMITS, **overrides}[name]

    return resolve


def _throttled(rate_name, http_method, *, key="user"):
    """Rate-limit one HTTP method of a view and flag it for the schema, which
    reads ``_forum_throttled_methods`` on any view (``api_schema``).

    The counter is the rate name's, so every route under one name spends the
    same budget. django-ratelimit would otherwise count each handler apart, and
    it hashes its ``method`` argument into the counter, so none is passed:
    ``method_decorator`` already limits the wrapper to one handler.
    """

    def decorate(cls):
        cls = method_decorator(
            ratelimit(group=f"events:{rate_name}", key=key, rate=_rate(rate_name)),
            name=http_method.lower(),
        )(cls)
        cls._forum_throttled_methods = {
            *getattr(cls, "_forum_throttled_methods", ()),
            http_method.upper(),
        }
        return cls

    return decorate


class EventThreadInputSerializer(serializers.Serializer):
    forum = serializers.CharField(help_text="The slug of a forum to start it in.")


class EventCreateSerializer(EventInputSerializer):
    forum = serializers.CharField(
        required=False,
        help_text="The slug of a forum to start the event's thread in. None if left out.",
    )


class EventThreadErrorSerializer(serializers.Serializer):
    code = serializers.CharField(
        help_text="rate_limited, not_live, event_over or failed."
    )
    message = serializers.CharField()


class EventCreatedSerializer(EventDetailSerializer):
    thread_error = EventThreadErrorSerializer(
        allow_null=True,
        help_text="Why the thread asked for was not started. The event is published.",
    )

    class Meta(EventDetailSerializer.Meta):
        fields = [*EventDetailSerializer.Meta.fields, "thread_error"]
        read_only_fields = fields


class NoFreeSlug(APIException):
    status_code = 409
    default_detail = THREAD_NO_SLUG
    default_code = "failed"


class IsHost(BasePermission):
    """The host alone, who becomes the thread's author: not staff."""

    def has_object_permission(self, request, view, obj):
        return obj.host_id is not None and obj.host_id == request.user.pk


def ensure_thread(event: Event, board: Forum, request: Request) -> bool:
    """Start the event's thread if it has none, and say whether it had none. Every
    attempt to start one spends the member's budget for forum topics, a refused one
    included; finding one that exists spends nothing."""
    if EventThread.objects.filter(event=event).exists():
        return False
    spend_topic_create(request)
    start_thread(event, board, request)
    return True


def failure(code: str, message: str = "") -> dict[str, str]:
    text = message or str({**MESSAGES, **THREAD_ERRORS}[code])
    return {"code": code, "message": text}


def thread_error(event: Event, board: Forum, request: Request) -> dict | None:
    """Start a published event's thread. Nothing that goes wrong may fail the
    request: the event is already up."""
    try:
        ensure_thread(event, board, request)
    except Ratelimited:
        return failure("rate_limited")
    except ThreadRefused as refusal:
        return failure(refusal.code)
    except ValidationError:
        return failure("failed", THREAD_TOO_LONG)
    except Exception:
        logger.exception("[EVENTS] No forum thread for new event %s", event.pk)
        return failure("failed")
    return None


# The package already documents a 429 on create (its daily limit), so the schema
# hook leaves that one alone: the header the rate limit sends is declared here.
# The throttle goes on last: under ``extend_schema_view`` its wrapper would share
# the package view's schema, and the header would be written there too.
@_throttled("create", "POST")
@extend_schema_view(
    post=extend_schema(
        description=(
            "An Idempotency-Key holding a UUID makes a retry safe: the same key "
            "answers 200 with the first event. With forum, also starts the event's "
            "forum thread, if it has none: a forum the member may not post in is "
            "refused before anything is published, and any later failure is in "
            "thread_error beside the published event."
        ),
        request=EventCreateSerializer,
        responses={
            200: EventCreatedSerializer,
            201: EventCreatedSerializer,
            **{code: EventErrorSerializer for code in (400, 401, 403, 409, 429)},
        },
        parameters=[
            OpenApiParameter(
                "Retry-After",
                int,
                OpenApiParameter.HEADER,
                response=[429],
                description=(
                    "Seconds to wait. Sent when the rate limit refused (code "
                    "rate_limit_exceeded), not for the daily limit (code "
                    "daily_limit)."
                ),
            )
        ],
    )
)
class EventListView(event_views.EventListView):
    def create(self, request):
        board = None
        # A body that is not an object is the package's to refuse.
        if isinstance(request.data, dict) and "forum" in request.data:
            board = forum_to_post_in(request, request.data["forum"])
        response = super().create(request)
        error = None
        if board is not None:
            event = Event.objects.get(slug=response.data["slug"])
            error = thread_error(event, board, request)
            response.data["discussion"] = discussion(event, request)
        response.data["thread_error"] = error
        return response


@_throttled("edit", "PATCH")
class EventDetailView(event_views.EventDetailView):
    pass


@_throttled("edit", "POST")
class EventCancelView(event_views.EventCancelView):
    pass


@_throttled("restore", "POST")
class EventRestoreView(event_views.EventRestoreView):
    pass


@_throttled("edit", "PATCH")
class EventDateView(event_views.EventDateView):
    pass


@_throttled("edit", "POST")
class EventDateCancelView(event_views.EventDateCancelView):
    pass


@_throttled("restore", "POST")
class EventDateRestoreView(event_views.EventDateRestoreView):
    pass


@_throttled("cover", "PUT")
@_throttled("cover", "DELETE")
class EventCoverView(event_views.EventCoverView):
    pass


@_throttled("attendance", "PUT")
@_throttled("attendance", "DELETE")
class EventAttendanceView(event_views.EventAttendanceView):
    pass


@_throttled("report", "POST")
class EventReportView(event_views.EventReportView):
    pass


@_throttled("calendar", "GET", key=client_ip_key)
class EventCalendarView(event_views.EventCalendarView):
    pass


class EventThreadView(event_views.EventRouteMixin, APIView):
    permission_classes = [IsAuthenticated, IsHost]
    # Limited in ``ensure_thread``, since a request that starts nothing is free. The
    # schema's marker is for decorated handlers, so ``post`` documents its own 429.

    @extend_schema(
        operation_id="events_thread",
        summary="Start the event's forum thread",
        description=(
            "The host only. Answers 200 if the event already has its thread, which "
            "stays where it is. Spends the same rate limit as starting a forum topic. "
            "A 409 with code failed means that another forum may take it."
        ),
        request=EventThreadInputSerializer,
        responses={
            200: EventDetailSerializer,
            201: EventDetailSerializer,
            **event_views.EVENT_ERRORS,
            429: RATE_LIMITED,
        },
    )
    def post(self, request: Request, slug: str) -> Response:
        event = self.get_event()
        wanted = event_views.validated(EventThreadInputSerializer, request)
        board = forum_to_post_in(request, wanted["forum"])
        try:
            started = ensure_thread(event, board, request)
        except ThreadRefused as refusal:
            raise EventError(refusal.code) from refusal
        except SlugUnavailable as error:
            raise NoFreeSlug from error
        return event_views.page_response(request, event, 201 if started else 200)
