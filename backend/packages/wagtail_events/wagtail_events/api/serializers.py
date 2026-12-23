"""The shapes the read API returns."""

from zoneinfo import ZoneInfo

from django.utils.dates import WEEKDAYS
from django.utils.formats import date_format
from django.utils.translation import gettext as _
from rest_framework import serializers
from wagtail.images.models import SourceImageIOError

from ..conf import resolve_callable
from ..models import Event, EventCategory, EventDate
from .queries import COVER_FILTER

try:  # Schema annotations are optional — hosts without drf-spectacular still work.
    from drf_spectacular.utils import extend_schema_field
except ImportError:  # pragma: no cover

    def extend_schema_field(field):  # type: ignore[misc]
        def decorator(method):
            return method

        return decorator


LOCAL_FORMAT = "%Y-%m-%dT%H:%M"
ALL_DAY_END = (
    "For an all-day event this is exclusive: midnight after the last day, so "
    "the last day shown is the day before."
)
# The host's MEMBER_CARD hook decides the keys.
MEMBER_CARD_SCHEMA = {
    "type": "object",
    "additionalProperties": True,
    "description": (
        "A member, as the host describes them. By default username, "
        "display_name and avatar_url."
    ),
}


def member_card(user, request) -> dict:
    """The host's card for ``user``, who is None once their account is
    deleted."""
    hook = resolve_callable("MEMBER_CARD")
    if hook is not None:
        card: dict = hook(user, request)
        return card
    if user is None:
        return {
            "username": "",
            "display_name": _("Deleted member"),
            "avatar_url": None,
        }
    # Never the full name or the email: these cards reach other members and,
    # for hosts, anonymous readers.
    username = user.get_username()
    return {"username": username, "display_name": username, "avatar_url": None}


def repeat_text(event: Event) -> str:
    """For example "Every Saturday until Oct 30, 2027"; empty when the event
    does not repeat."""
    if not event.repeat_interval or event.repeat_until is None:
        return ""
    names = [str(WEEKDAYS[day]) for day in sorted(set(event.repeat_weekdays))]
    days = names[-1]
    if len(names) > 1:
        days = _("%(first)s and %(last)s") % {
            "first": ", ".join(names[:-1]),
            "last": days,
        }
    pattern = (
        _("Every %(days)s until %(until)s")
        if event.repeat_interval == 1
        else _("Every other %(days)s until %(until)s")
    )
    return pattern % {
        "days": days,
        "until": date_format(event.repeat_until, "M j, Y"),
    }


class EventCategorySerializer(serializers.ModelSerializer):
    class Meta:
        model = EventCategory
        fields = ["slug", "name"]
        read_only_fields = fields


class EventSummarySerializer(serializers.ModelSerializer):
    cover_url = serializers.SerializerMethodField()
    category = EventCategorySerializer()
    is_online = serializers.SerializerMethodField(
        help_text="Online only: there is no place to travel to."
    )
    repeat_text = serializers.SerializerMethodField()
    # A plain string: a schema enum for "status" would collide with a host's own.
    status = serializers.CharField(read_only=True, help_text="live or cancelled.")
    host = serializers.SerializerMethodField()

    class Meta:
        model = Event
        fields = [
            "slug",
            "title",
            "cover_url",
            "category",
            "venue_name",
            "city",
            "region",
            "country",
            "is_online",
            "timezone",
            "all_day",
            "status",
            "repeat_text",
            "host",
        ]
        # Output only: the schema then lists each as always present.
        read_only_fields = fields

    def get_cover_url(self, event) -> str | None:
        if event.cover is None:
            return None
        try:
            url = event.cover.get_rendition(COVER_FILTER).url
        except SourceImageIOError:
            # The file is gone: the card goes without it.
            return None
        absolute: str = self.context["request"].build_absolute_uri(url)
        return absolute

    def get_is_online(self, event) -> bool:
        # An event with any part of a place has a city (services check it).
        return bool(event.online_url) and not event.city

    def get_repeat_text(self, event) -> str:
        return repeat_text(event)

    @extend_schema_field(MEMBER_CARD_SCHEMA)
    def get_host(self, event):
        return member_card(event.host, self.context["request"])


# Reads a row of ``queries.date_cards``. (A docstring here would be published as
# the schema's description.)
class EventDateSerializer(serializers.ModelSerializer):
    local_start = serializers.SerializerMethodField(
        help_text="starts_at as wall time in the event's zone."
    )
    local_end = serializers.SerializerMethodField(
        help_text=f"ends_at as wall time in the event's zone. {ALL_DAY_END}"
    )
    cancelled = serializers.SerializerMethodField()
    attending_count = serializers.IntegerField()
    my_reply = serializers.CharField(
        allow_null=True,
        help_text="The viewer's own reply: attending, not_attending or null.",
    )

    class Meta:
        model = EventDate
        fields = [
            "uuid",
            "starts_at",
            "ends_at",
            "local_start",
            "local_end",
            "local_date",
            "cancelled",
            "note",
            "attending_count",
            "my_reply",
        ]
        read_only_fields = fields

    def get_local_start(self, row) -> str:
        return self._local(row, row.starts_at)

    def get_local_end(self, row) -> str:
        return self._local(row, row.ends_at)

    def get_cancelled(self, row) -> bool:
        return row.cancelled_at is not None

    @staticmethod
    def _local(row, moment) -> str:
        local = moment.astimezone(ZoneInfo(row.event.timezone))
        return f"{local:{LOCAL_FORMAT}}"


class DateCardSerializer(EventDateSerializer):
    event = EventSummarySerializer()

    class Meta(EventDateSerializer.Meta):
        fields = [*EventDateSerializer.Meta.fields, "event"]


class EventRepeatSerializer(serializers.Serializer):
    interval = serializers.IntegerField(help_text="Every 1 or 2 weeks.")
    weekdays = serializers.ListField(
        child=serializers.IntegerField(), help_text="Monday is 0."
    )
    until = serializers.DateField()


# The view sets ``can_edit``, ``has_reported`` and the three date attributes on
# the event.
class EventDetailSerializer(EventSummarySerializer):
    repeat = serializers.SerializerMethodField()
    can_edit = serializers.BooleanField()
    has_reported = serializers.BooleanField()
    next_date = EventDateSerializer(allow_null=True)
    upcoming_dates = EventDateSerializer(
        many=True, help_text="The first 60 dates that have not ended."
    )
    past_dates = EventDateSerializer(
        many=True, help_text="The last 10 dates that have ended, newest first."
    )

    class Meta(EventSummarySerializer.Meta):
        fields = [
            *EventSummarySerializer.Meta.fields,
            "address",
            "description",
            "online_url",
            "external_url",
            "repeat",
            "can_edit",
            "has_reported",
            "next_date",
            "upcoming_dates",
            "past_dates",
        ]
        read_only_fields = fields

    @extend_schema_field(EventRepeatSerializer(allow_null=True))
    def get_repeat(self, event):
        if not event.repeat_interval:
            return None
        return EventRepeatSerializer(
            {
                "interval": event.repeat_interval,
                "weekdays": event.repeat_weekdays,
                "until": event.repeat_until,
            }
        ).data


class EventRegionSerializer(serializers.Serializer):
    code = serializers.CharField()
    name = serializers.CharField()


class EventCountrySerializer(serializers.Serializer):
    code = serializers.CharField()
    name = serializers.CharField()
    regions = EventRegionSerializer(many=True)


class EventCitySerializer(serializers.Serializer):
    key = serializers.CharField(help_text="The value of the list's city filter.")
    label = serializers.CharField()


class EventOptionsSerializer(serializers.Serializer):
    can_create = serializers.BooleanField()
    categories = EventCategorySerializer(many=True)
    countries = EventCountrySerializer(many=True)
    cities = EventCitySerializer(many=True)
