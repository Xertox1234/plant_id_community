"""Host mount of the events API with rate-limited views.

Mirrors ``wagtail_events.api.urls``: the same routes, names and ``app_name``, and
one of this app's own, ``event-thread``. ``tests/test_api_mounted.py`` fails if the
two differ otherwise.
"""

from django.urls import path

# Reads with no limit: mounted straight from the package.
from wagtail_events.api.views import EventDateAttendeesView, EventOptionsView

from .api import (
    EventAttendanceView,
    EventCalendarView,
    EventCancelView,
    EventCoverView,
    EventDateCancelView,
    EventDateRestoreView,
    EventDateView,
    EventDetailView,
    EventListView,
    EventReportView,
    EventRestoreView,
    EventThreadView,
)

app_name = "wagtail_events_api"

DATE = "events/<slug:slug>/dates/<uuid:date_uuid>/"

urlpatterns = [
    path("events/", EventListView.as_view(), name="event-list"),
    # Before the slug route, as in the package.
    path("events/options/", EventOptionsView.as_view(), name="event-options"),
    path("events/<slug:slug>/", EventDetailView.as_view(), name="event-detail"),
    path("events/<slug:slug>/cancel/", EventCancelView.as_view(), name="event-cancel"),
    path(
        "events/<slug:slug>/restore/", EventRestoreView.as_view(), name="event-restore"
    ),
    path("events/<slug:slug>/report/", EventReportView.as_view(), name="event-report"),
    path("events/<slug:slug>/cover/", EventCoverView.as_view(), name="event-cover"),
    path(
        "events/<slug:slug>/calendar.ics",
        EventCalendarView.as_view(),
        name="event-calendar",
    ),
    path("events/<slug:slug>/thread/", EventThreadView.as_view(), name="event-thread"),
    path(DATE, EventDateView.as_view(), name="event-date"),
    path(f"{DATE}cancel/", EventDateCancelView.as_view(), name="event-date-cancel"),
    path(f"{DATE}restore/", EventDateRestoreView.as_view(), name="event-date-restore"),
    path(
        f"{DATE}attendance/",
        EventAttendanceView.as_view(),
        name="event-date-attendance",
    ),
    path(
        f"{DATE}attendees/",
        EventDateAttendeesView.as_view(),
        name="event-date-attendees",
    ),
]
