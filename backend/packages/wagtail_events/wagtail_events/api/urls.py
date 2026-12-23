from django.urls import path

from .views import (
    EventDateAttendeesView,
    EventDetailView,
    EventListView,
    EventOptionsView,
)

app_name = "wagtail_events_api"

urlpatterns = [
    path("events/", EventListView.as_view(), name="event-list"),
    # Before the slug route. No event can take "options": every slug ends in a
    # random suffix.
    path("events/options/", EventOptionsView.as_view(), name="event-options"),
    path("events/<slug:slug>/", EventDetailView.as_view(), name="event-detail"),
    path(
        "events/<slug:slug>/dates/<uuid:date_uuid>/attendees/",
        EventDateAttendeesView.as_view(),
        name="event-date-attendees",
    ),
]
