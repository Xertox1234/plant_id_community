"""The forum's topic page with the topic's event on it."""

from typing import Any

from apps.forum_host import api as forum_api
from django.db.models import F
from django.utils import timezone
from drf_spectacular.utils import (
    PolymorphicProxySerializer,
    extend_schema,
    extend_schema_field,
)
from rest_framework import serializers
from wagtail_events.api.queries import date_cards, hidden_user_ids, member_relations
from wagtail_events.api.serializers import EventDateSerializer, EventSummarySerializer
from wagtail_events.models import Event
from wagtail_forum.api.serializers import (
    TopicDetailSerializer as ForumTopicDetailSerializer,
)

EVENT = "event_thread__event"


# The view sets ``ended`` and the two dates on the event, in ``load_card``.
class TopicEventCardSerializer(EventSummarySerializer):
    ended = serializers.BooleanField(
        help_text="No date is still to end, cancelled ones included."
    )
    next_date = EventDateSerializer(
        allow_null=True, help_text="The first date that is on and has not ended."
    )
    last_date = EventDateSerializer(
        allow_null=True, help_text="The latest date that was on and has ended."
    )

    class Meta(EventSummarySerializer.Meta):
        fields = [
            *EventSummarySerializer.Meta.fields,
            "ended",
            "next_date",
            "last_date",
        ]
        read_only_fields = fields


class TopicEventRemovedSerializer(serializers.Serializer):
    status = serializers.CharField(help_text="Always removed. Nothing else is told.")


def load_card(event: Any, viewer) -> Any:
    """Set what ``TopicEventCardSerializer`` reads beyond the event's own fields,
    in two queries however many dates there are."""
    now = timezone.now()
    rows = date_cards(viewer).filter(event=event)
    # Dates that are on come first, so a cancelled one here means none is.
    to_come = (
        rows.filter(ends_at__gt=now)
        .order_by(F("cancelled_at").asc(nulls_first=True), "starts_at", "id")
        .first()
    )
    event.ended = to_come is None
    event.next_date = to_come if to_come and to_come.cancelled_at is None else None
    over = rows.filter(ends_at__lte=now, cancelled_at=None)
    event.last_date = over.order_by("-starts_at", "-id").first()
    return event


class TopicDetailSerializer(ForumTopicDetailSerializer):
    event = serializers.SerializerMethodField(
        help_text=(
            "The event the topic is the thread of. Null if there is none, or if the "
            "viewer has blocked its host."
        )
    )

    class Meta(ForumTopicDetailSerializer.Meta):
        fields = [*ForumTopicDetailSerializer.Meta.fields, "event"]

    @extend_schema_field(
        PolymorphicProxySerializer(
            component_name="TopicEvent",
            serializers=[TopicEventCardSerializer, TopicEventRemovedSerializer],
            resource_type_field_name=None,
            allow_null=True,
        )
    )
    def get_event(self, topic):
        # The view joins it, so a topic without one costs no query.
        link = getattr(topic, "event_thread", None)
        if link is None:
            return None
        event, viewer = link.event, self.context["request"].user
        if event.host_id in hidden_user_ids(viewer):
            return None
        if event.status == Event.REMOVED:
            return {"status": Event.REMOVED}
        return TopicEventCardSerializer(
            load_card(event, viewer), context=self.context
        ).data


@extend_schema(responses={200: TopicDetailSerializer, 404: dict})
class TopicDetailView(forum_api.TopicDetailView):
    serializer_class = TopicDetailSerializer

    def get_queryset(self):
        return (
            super()
            .get_queryset()
            .select_related(
                f"{EVENT}__category",
                f"{EVENT}__cover",
                *member_relations(f"{EVENT}__host"),
            )
        )
