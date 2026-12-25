"""What ties an event to the rest of the app."""

from django.db import models
from wagtail_events.models import Event
from wagtail_forum.models import Topic


class EventThread(models.Model):
    """An event's one forum thread, for all its dates."""

    event = models.OneToOneField(
        Event, on_delete=models.CASCADE, related_name="thread_link"
    )
    topic = models.OneToOneField(
        Topic, on_delete=models.CASCADE, related_name="event_thread"
    )
    created_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        return f"topic {self.topic_id} of event {self.event_id}"
