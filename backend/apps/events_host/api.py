"""Rate-limited wrappers around the wagtail_events API views.

The package leaves throttling to the host; ``api_urls`` mounts these in place
of ``wagtail_events.api.urls``. Rates resolve through
``settings.EVENT_RATELIMITS`` at request time.
"""

from apps.core.ratelimit import client_ip_key, ratelimit
from django.conf import settings
from django.utils.decorators import method_decorator
from drf_spectacular.utils import OpenApiParameter, extend_schema, extend_schema_view
from wagtail_events.api import views as event_views

from .constants import DEFAULT_EVENT_RATELIMITS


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


# The package already documents a 429 on create (its daily limit), so the schema
# hook leaves that one alone: the header the rate limit sends is declared here.
# The throttle goes on last: under ``extend_schema_view`` its wrapper would share
# the package view's schema, and the header would be written there too.
@_throttled("create", "POST")
@extend_schema_view(
    post=extend_schema(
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
        ]
    )
)
class EventListView(event_views.EventListView):
    pass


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
