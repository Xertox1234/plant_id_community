"""The reads behind the API. Every one of them leaves removed events out."""

from collections import Counter, defaultdict
from datetime import datetime

from django.db.models import (
    CharField,
    Count,
    OuterRef,
    Prefetch,
    QuerySet,
    Subquery,
    Value,
)
from django.db.models.functions import Coalesce
from django.utils import timezone
from wagtail.images import get_image_model

from ..conf import get_setting, resolve_callable
from ..images import COVER_FILTER
from ..models import Attendance, Event, EventDate

CITY_OPTIONS_LIMIT = 50


def visible_events() -> QuerySet[Event]:
    """Live and cancelled events: what anyone may open."""
    return Event.objects.exclude(status=Event.REMOVED)


def date_cards(viewer) -> QuerySet[EventDate]:
    """The dates of visible events, each with ``attending_count`` (everyone's
    replies) and ``my_reply`` (the viewer's own, or None)."""
    attending = (
        Attendance.objects.filter(
            event_date=OuterRef("pk"), status=Attendance.ATTENDING
        )
        .values("event_date")
        .annotate(total=Count("pk"))
        .values("total")
    )
    my_reply: Subquery | Value = Value(None, output_field=CharField())
    if viewer.is_authenticated:
        my_reply = Subquery(
            Attendance.objects.filter(event_date=OuterRef("pk"), user=viewer).values(
                "status"
            )[:1]
        )
    return (
        EventDate.objects.exclude(event__status=Event.REMOVED)
        .select_related("event")
        .annotate(attending_count=Coalesce(Subquery(attending), 0), my_reply=my_reply)
    )


def cover_prefetch(lookup: str) -> Prefetch:
    """Covers and their renditions in two queries, however many rows there
    are."""
    images = get_image_model().objects.prefetch_renditions(COVER_FILTER)
    return Prefetch(lookup, queryset=images)


def member_relations(path: str) -> list[str]:
    """For ``select_related``: the member at ``path``, with what the host's
    card reads of them."""
    extra = get_setting("MEMBER_SELECT_RELATED")
    return [path, *(f"{path}__{relation}" for relation in extra)]


def hidden_user_ids(viewer) -> set[int]:
    """The users the host hides from this viewer. A signed-out visitor has
    blocked nobody, so the host is not asked."""
    return _asked("HIDDEN_USER_IDS", viewer)


def hidden_attendee_ids(viewer, event: Event) -> set[int]:
    """The users whose name ``viewer`` may not see among those attending
    ``event``: whom the viewer hid, and who hid the viewer. A host still sees
    everyone they hid themselves who is coming to their own event."""
    hidden = _asked("HIDDEN_BY_USER_IDS", viewer)
    if event.host_id != viewer.pk:
        hidden |= hidden_user_ids(viewer)
    return hidden


def _asked(name: str, viewer) -> set[int]:
    hook = resolve_callable(name)
    if hook is None or not viewer.is_authenticated:
        return set()
    return set(hook(viewer))


def cancel_scope(event: Event, now: datetime) -> dict[str, int]:
    """What cancelling ``event`` would reach: its dates still on, and the members
    attending any of them. The host is left out, as they are not told. Members the
    viewer has hidden count: this is a number, not names."""
    dates = event.dates.filter(cancelled_at=None, ends_at__gt=now)
    replies = Attendance.objects.filter(
        event_date__in=dates, status=Attendance.ATTENDING
    ).exclude(user=event.host_id)
    return {
        "dates": dates.count(),
        "people": replies.aggregate(people=Count("user", distinct=True))["people"],
    }


def city_options(hidden: set[int]) -> list[dict[str, str]]:
    """The cities with the most upcoming dates, each labelled with its most
    common spelling. Cities with the same label, whatever its case, also name
    their region, and their country if the region's code is the same too."""
    rows = (
        EventDate.objects.filter(
            event__status=Event.LIVE,
            cancelled_at=None,
            ends_at__gt=timezone.now(),
        )
        .exclude(event__city_key="")
        .exclude(event__host_id__in=hidden)
        .values_list("event__city_key", "event__city")
        .annotate(total=Count("pk"))
    )
    spellings: dict[str, Counter[str]] = defaultdict(Counter)
    for key, city, total in rows:
        spellings[key][city] += total
    busiest = sorted(spellings, key=lambda key: (-spellings[key].total(), key))
    cities = []
    for key in busiest[:CITY_OPTIONS_LIMIT]:
        country, region, _ = key.split("|", 2)
        label = min(spellings[key].items(), key=lambda s: (-s[1], s[0]))[0]
        cities.append((key, label, region, country))
    same_label = Counter(label.casefold() for _, label, _, _ in cities)
    same_region = Counter((label.casefold(), region) for _, label, region, _ in cities)
    options = []
    for key, label, region, country in cities:
        parts = [label]
        if same_label[label.casefold()] > 1:
            parts.append(region)
        if same_region[label.casefold(), region] > 1:
            parts.append(country)
        options.append({"key": key, "label": ", ".join(parts)})
    return options
